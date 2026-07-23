# frozen_string_literal: true

module InfoDash
  module Boot
    module_function

    # This is the composition root. Keeping construction here leaves routes,
    # policies, and repositories narrow and shows startup order in one place. A
    # service locator or framework callbacks would hide those dependencies.
    def call(
      config_path:,
      secrets_path:,
      loader: Config::Loader.new,
      source_registry: Sources::Registry.new,
      handlers: Jobs::HandlerRegistry.new,
      clock: Clock.new,
      random: Random.new,
      logger: Jobs::StderrLogger.new,
      install_signal_handlers: true
    )
      # Validate before opening SQLite so bad operator input cannot partially
      # activate. Reconciliation waits until migrations establish the schema.
      config = loader.load(config_path: config_path, secrets_path: secrets_path)
      database = Database.connect(
        path: config.database_path,
        max_connections: config.worker_count + 5
      )
      Database.migrate(database)

      # Repositories share one bounded pool. Separate clients per component would
      # waste connections and weaken transaction coordination on the Pi.
      profiles = Repositories::ProfileRepository.new(database)
      sources = Repositories::SourceRepository.new(database)
      tokens = Repositories::TokenRepository.new(database)
      Config::Reconciler.new(database:, profiles:, sources:, tokens:).call(config)

      queue = Jobs::Queue.new(database, clock: clock)
      runtime_states = Repositories::SourceRuntimeRepository.new(database, clock: clock)
      scheduler = Jobs::Scheduler.new(
        queue: queue,
        runtime_states: runtime_states,
        registry: source_registry,
        clock: clock,
        random: random
      )
      scheduler.tick(sources: sources.all)
      worker_pool = Jobs::WorkerPool.new(
        queue: queue,
        handlers: handlers,
        size: config.worker_count,
        clock: clock,
        logger: logger
      ).start

      attempts = Repositories::AttemptRepository.new(database, clock: clock)
      diagnostics = Diagnostics::Service.new(
        policy: Auth::Policy.new(profiles),
        runtime_states: runtime_states,
        attempts: attempts,
        worker_pool: worker_pool,
        scheduler: scheduler,
        queue: queue,
        clock: clock
      )

      app = API.build(
        token_verifier: Auth::TokenVerifier.new(tokens),
        policy: Auth::Policy.new(profiles),
        readiness: readiness(
          database: database,
          scheduler: scheduler,
          worker_pool: worker_pool,
          queue: queue,
          expected_workers: config.worker_count,
          clock: clock
        ),
        diagnostics: diagnostics
      )
      runtime = Runtime.new(app:, config:, database:, scheduler:, worker_pool:)
      runtime.install_signal_handlers if install_signal_handlers
      runtime
    # Release the pool on partial boot and preserve the original failure for the
    # CLI or service manager to report.
    rescue
      worker_pool&.stop(grace_seconds: 0)
      database&.disconnect
      raise
    end

    # Probe at request time; successful boot is not proof SQLite remains healthy.
    def readiness(database:, scheduler:, worker_pool:, queue:, expected_workers:, clock:)
      lambda do
        database_healthy = database.test_connection
        scheduler_healthy = scheduler.last_tick_at && scheduler.last_tick_at >= clock.now - 60
        {
          "configuration" => true,
          "database" => database_healthy,
          "scheduler" => !!scheduler_healthy,
          "workers" => worker_pool.worker_count == expected_workers,
          "queue_claim" => queue.claim_healthy?
        }
      rescue Sequel::Error
        {
          "configuration" => true,
          "database" => false,
          "scheduler" => false,
          "workers" => worker_pool.worker_count == expected_workers,
          "queue_claim" => false
        }
      end
    end
    private_class_method :readiness
  end
end
