# frozen_string_literal: true

require "spec_helper"

# Vertical completion proof: one durable handler records every execution, retries
# at injected jitter instants, and eventually completes without duplicate work.
RSpec.describe "durable jobs completion scenario", type: :integration do
  let(:clock) { TestClock.new(Time.utc(2026, 7, 22, 12)) }
  let(:logger) do
    Class.new do
      def error(*) = nil
    end.new
  end

  def prepare_source(database)
    config = InfoDash::Config::Loader.new.load(
      config_path: fixture("config/valid.yml"),
      secrets_path: fixture("config/valid-secrets.yml")
    )
    InfoDash::Config::Reconciler.new(
      database: database,
      profiles: InfoDash::Repositories::ProfileRepository.new(database),
      sources: InfoDash::Repositories::SourceRepository.new(database),
      tokens: InfoDash::Repositories::TokenRepository.new(database)
    ).call(config)
  end

  it "records two jittered failures followed by one success" do
    with_test_database do |database|
      prepare_source(database)
      queue = InfoDash::Jobs::Queue.new(database, clock: clock)
      attempts = InfoDash::Repositories::AttemptRepository.new(database, clock: clock)
      recorder = InfoDash::Diagnostics::AttemptRecorder.new(repository: attempts, clock: clock)
      handlers = InfoDash::Jobs::HandlerRegistry.new
      executions = 0
      handlers.register("probe") do |_job|
        recorder.record(source_id: "weather-feed", correlation_id: "probe-#{executions + 1}") do |_attempt|
          executions += 1
          raise "transient probe failure" if executions < 3
        end
      end
      retry_policy = InfoDash::Jobs::RetryPolicy.new(random: TestRandom.new(3, 7))
      pool = InfoDash::Jobs::WorkerPool.new(
        queue: queue,
        handlers: handlers,
        size: 3,
        clock: clock,
        logger: logger,
        lease_seconds: 60,
        retry_policy: retry_policy
      )
      id = queue.enqueue(
        kind: "probe",
        arguments: {"source_id" => "weather-feed"},
        available_at: clock.now,
        unique_key: "probe:weather-feed"
      )
      pool.start

      eventually do
        expect(database[:jobs].where(id: id).get(:state)).to eq("queued")
        expect(database[:jobs].where(id: id).get(:attempts)).to eq(1)
      end
      expect(database[:jobs].where(id: id).get(:available_at)).to eq(clock.now + 3)

      clock.advance(3)
      pool.wake
      eventually { expect(database[:jobs].where(id: id).get(:attempts)).to eq(2) }
      expect(database[:jobs].where(id: id).get(:available_at)).to eq(clock.now + 7)

      clock.advance(7)
      pool.wake
      eventually { expect(database[:jobs].where(id: id).get(:state)).to eq("completed") }

      expect(executions).to eq(3)
      expect(database[:fetch_attempts].order(:id).select_map(:outcome)).to eq(%w[failure failure success])
      expect(database[:jobs].where(unique_key: "probe:weather-feed").count).to eq(1)
    ensure
      pool&.stop(grace_seconds: 1)
    end
  end

  it "reclaims a lease after a simulated runtime restart" do
    with_test_database do |database|
      first_runtime_queue = InfoDash::Jobs::Queue.new(database, clock: clock)
      id = first_runtime_queue.enqueue(kind: "probe", arguments: {}, available_at: clock.now)
      abandoned = first_runtime_queue.claim(now: clock.now, lease_seconds: 60)

      clock.advance(61)
      restarted_queue = InfoDash::Jobs::Queue.new(database, clock: clock)
      reclaimed = restarted_queue.claim(now: clock.now, lease_seconds: 60)

      expect(reclaimed.id).to eq(id)
      expect(reclaimed.lease_token).not_to eq(abandoned.lease_token)
    end
  end
end
