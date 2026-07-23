# frozen_string_literal: true

require "spec_helper"

# Scheduler tests combine persisted runtime state with the durable queue. Calling
# tick repeatedly must never create duplicate active fetches.
RSpec.describe InfoDash::Jobs::Scheduler, type: :integration do
  let(:clock) { TestClock.new(Time.utc(2026, 7, 22, 12)) }

  def load_config
    InfoDash::Config::Loader.new.load(
      config_path: fixture("config/valid.yml"),
      secrets_path: fixture("config/valid-secrets.yml")
    )
  end

  def register_feed(registry)
    registry.register(
      "feed",
      pull: true,
      adapter: Object.new,
      repository: Object.new,
      snapshot_builder: Object.new,
      retention: Object.new
    )
  end

  it "enqueues first-seen pull sources immediately and idempotently" do
    with_test_database do |database|
      config = load_config
      profiles = InfoDash::Repositories::ProfileRepository.new(database)
      sources = InfoDash::Repositories::SourceRepository.new(database)
      InfoDash::Config::Reconciler.new(
        database: database,
        profiles: profiles,
        sources: sources,
        tokens: InfoDash::Repositories::TokenRepository.new(database)
      ).call(config)
      queue = InfoDash::Jobs::Queue.new(database, clock: clock)
      runtime_states = InfoDash::Repositories::SourceRuntimeRepository.new(database, clock: clock)
      registry = InfoDash::Sources::Registry.new
      register_feed(registry)
      scheduler = described_class.new(
        queue: queue,
        runtime_states: runtime_states,
        registry: registry,
        clock: clock,
        random: TestRandom.new
      )

      2.times { scheduler.tick(sources: sources.all) }
      job = queue.claim(now: clock.now, lease_seconds: 60)

      expect(scheduler.last_tick_at).to eq(clock.now)
      expect(job.kind).to eq("fetch_source")
      expect(job.arguments).to eq("source_id" => "weather-feed")
      expect(queue.claim(now: clock.now, lease_seconds: 60)).to be_nil
    end
  end

  it "records success with bounded interval jitter and skips attention sources" do
    with_test_database do |database|
      config = load_config
      profiles = InfoDash::Repositories::ProfileRepository.new(database)
      sources = InfoDash::Repositories::SourceRepository.new(database)
      InfoDash::Config::Reconciler.new(
        database: database,
        profiles: profiles,
        sources: sources,
        tokens: InfoDash::Repositories::TokenRepository.new(database)
      ).call(config)
      queue = InfoDash::Jobs::Queue.new(database, clock: clock)
      states = InfoDash::Repositories::SourceRuntimeRepository.new(database, clock: clock)
      registry = InfoDash::Sources::Registry.new
      register_feed(registry)
      scheduler = described_class.new(
        queue: queue,
        runtime_states: states,
        registry: registry,
        clock: clock,
        random: TestRandom.new(-45)
      )
      source = sources.find("weather-feed")

      next_run = scheduler.record_success(source: source, completed_at: clock.now)
      expect(next_run).to eq(clock.now + 855)

      scheduler.tick(sources: [source])
      expect(queue.claim(now: next_run - 1, lease_seconds: 60)).to be_nil
      scheduled_job = queue.claim(now: next_run, lease_seconds: 60)
      expect(scheduled_job.id).not_to be_nil
      queue.complete(id: scheduled_job.id, lease_token: scheduled_job.lease_token)

      states.record_failure(
        source_id: source.id,
        attempted_at: clock.now,
        next_run_at: nil,
        attention_code: "invalid_credentials"
      )
      expect { scheduler.tick(sources: [source]) }.not_to change { database[:jobs].count }
    end
  end
end
