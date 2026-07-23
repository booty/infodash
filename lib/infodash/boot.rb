# frozen_string_literal: true

module InfoDash
  # Runtime makes resource ownership explicit: Boot creates the Rack app and
  # Sequel pool; whichever entry point owns the process must call shutdown.
  class Runtime
    attr_reader :app, :config, :database

    def initialize(app:, config:, database:)
      @app = app
      @config = config
      @database = database
    end

    def shutdown
      database.disconnect
    end
  end

  module Boot
    module_function

    # This is the composition root. Keeping construction here leaves routes,
    # policies, and repositories narrow and shows startup order in one place. A
    # service locator or framework callbacks would hide those dependencies.
    def call(config_path:, secrets_path:, loader: Config::Loader.new)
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

      app = API.build(
        token_verifier: Auth::TokenVerifier.new(tokens),
        policy: Auth::Policy.new(profiles),
        readiness: readiness(database)
      )
      Runtime.new(app:, config:, database:)
    # Release the pool on partial boot and preserve the original failure for the
    # CLI or service manager to report.
    rescue
      database&.disconnect
      raise
    end

    # Probe at request time; successful boot is not proof SQLite remains healthy.
    def readiness(database)
      lambda do
        database_healthy = database.test_connection
        {"configuration" => true, "database" => database_healthy}
      rescue Sequel::Error
        {"configuration" => true, "database" => false}
      end
    end
    private_class_method :readiness
  end
end
