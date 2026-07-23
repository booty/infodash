# frozen_string_literal: true

require "spec_helper"

# Recording tests use real tables because the contract is durable, ordered,
# sanitized diagnostics even when a handler raises and the worker later retries.
RSpec.describe InfoDash::Diagnostics::AttemptRecorder, type: :integration do
  let(:clock) { TestClock.new(Time.utc(2026, 7, 22, 12)) }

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

  it "persists ordered allowlisted stages and a successful outcome" do
    with_test_database do |database|
      prepare_source(database)
      repository = InfoDash::Repositories::AttemptRepository.new(database, clock: clock)
      recorder = described_class.new(repository: repository, clock: clock)

      result = recorder.record(source_id: "weather-feed", correlation_id: "corr-1") do |attempt|
        attempt.stage(
          "fetch",
          metadata: {
            "url" => "https://example.test/feed?api_key=secret",
            "authorization" => "Bearer secret",
            "content_type" => "application/atom+xml",
            "bytes" => 512,
            "unknown" => "drop me"
          }
        )
        clock.advance(0.25)
        attempt.stage("parse", metadata: {"item_count" => 3}, reader_safe: true)
        :handler_result
      end

      record = repository.first
      expect(result).to eq(:handler_result)
      expect(record.outcome).to eq("success")
      expect(record.duration_ms).to eq(250)
      expect(record.stages.map(&:name)).to eq(%w[fetch parse])
      expect(record.stages.first.metadata).to eq(
        "url" => "https://example.test/feed?api_key=%5BREDACTED%5D",
        "content_type" => "application/atom+xml",
        "bytes" => 512
      )
      expect(record.stages.last.reader_safe).to be(true)
    end
  end

  it "records a classified sanitized failure and re-raises" do
    with_test_database do |database|
      prepare_source(database)
      repository = InfoDash::Repositories::AttemptRepository.new(database, clock: clock)
      failure = InfoDash::Diagnostics::Failure.new(
        classification: "transient",
        code: "provider_error",
        message: "GET https://example.test/feed?token=secret failed with Bearer abc",
        http_status: 503
      )
      classifier = Class.new do
        def initialize(failure)
          @failure = failure
        end

        def call(_error)
          @failure
        end
      end.new(failure)
      recorder = described_class.new(repository: repository, clock: clock, classifier: classifier)

      expect do
        recorder.record(source_id: "weather-feed", correlation_id: "corr-2") do |_attempt|
          clock.advance(0.1)
          raise "provider exploded"
        end
      end.to raise_error(RuntimeError, "provider exploded")

      record = repository.first
      expect(record.outcome).to eq("failure")
      expect(record.classification).to eq("transient")
      expect(record.error_code).to eq("provider_error")
      expect(record.error_message).not_to include("secret", "Bearer abc")
      expect(record.http_status).to eq(503)
      expect(record.duration_ms).to eq(100)
    end
  end

  it "can record a not-modified fetch with zero changed items" do
    with_test_database do |database|
      prepare_source(database)
      repository = InfoDash::Repositories::AttemptRepository.new(database, clock: clock)
      recorder = described_class.new(repository: repository, clock: clock)

      recorder.record(source_id: "weather-feed", correlation_id: "corr-3") do |attempt|
        attempt.not_modified!(http_status: 304, bytes_received: 0, items_processed: 0)
      end

      record = repository.first
      expect(record.outcome).to eq("not_modified")
      expect(record.http_status).to eq(304)
      expect(record.bytes_received).to eq(0)
      expect(record.items_processed).to eq(0)
    end
  end
end
