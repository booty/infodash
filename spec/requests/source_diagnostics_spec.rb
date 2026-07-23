# frozen_string_literal: true

require "spec_helper"

# Exercise diagnostics through authentication, policy, service, repository, and
# JSON rendering. Real SQLite rows prove pagination ordering and stage filtering.
RSpec.describe "source diagnostics", type: :request do
  include DatabaseHelpers

  let(:clock) { TestClock.new(Time.utc(2026, 7, 22, 12)) }
  let(:read_token) { "r" * 64 }
  let(:admin_token) { "a" * 64 }

  around do |example|
    with_test_database do |database|
      @database = database
      prepare_metadata
      example.run
    end
  end

  def prepare_metadata
    config = InfoDash::Config::Loader.new.load(
      config_path: fixture("config/valid.yml"),
      secrets_path: fixture("config/valid-secrets.yml")
    )
    @profiles = InfoDash::Repositories::ProfileRepository.new(@database, clock: -> { clock.now })
    sources = InfoDash::Repositories::SourceRepository.new(@database, clock: -> { clock.now })
    InfoDash::Config::Reconciler.new(
      database: @database,
      profiles: @profiles,
      sources: sources,
      tokens: InfoDash::Repositories::TokenRepository.new(@database, clock: -> { clock.now })
    ).call(config)
    @runtime_states = InfoDash::Repositories::SourceRuntimeRepository.new(@database, clock: clock)
    @runtime_states.record_failure(
      source_id: "weather-feed",
      attempted_at: clock.now,
      next_run_at: clock.now + 60,
      attention_code: nil
    )
    @attempts = InfoDash::Repositories::AttemptRepository.new(@database, clock: clock)
    3.times do |index|
      attempt_id = @attempts.start(
        source_id: "weather-feed",
        correlation_id: "corr-#{index}",
        started_at: clock.now
      )
      @attempts.add_stage(
        attempt_id: attempt_id,
        name: "fetch",
        metadata: {"status" => 503, "url" => "https://example.test/safe"},
        reader_safe: false,
        recorded_at: clock.now
      )
      @attempts.add_stage(
        attempt_id: attempt_id,
        name: "summary",
        metadata: {"item_count" => 0},
        reader_safe: true,
        recorded_at: clock.now
      )
      @attempts.finish(
        id: attempt_id,
        outcome: "failure",
        completed_at: clock.now,
        classification: "transient",
        error_code: "provider_unavailable",
        error_message: "Provider unavailable",
        http_status: 503,
        duration_ms: 25
      )
      clock.advance(1)
    end
  end

  def token_record(name:, raw:, capabilities:)
    InfoDash::Repositories::TokenRecord.new(
      name: name,
      digest: Digest::SHA256.hexdigest(raw),
      capabilities: capabilities.freeze,
      profiles: ["home"].freeze,
      created_at: clock.now,
      updated_at: clock.now
    ).freeze
  end

  def token_repository
    records = [
      token_record(name: "reader", raw: read_token, capabilities: ["read"]),
      token_record(name: "operator", raw: admin_token, capabilities: ["admin"])
    ]
    Class.new do
      def initialize(records)
        @records = records
      end

      def find_by_digest(digest)
        @records.find { |record| record.digest == digest }
      end
    end.new(records)
  end

  def app
    policy = InfoDash::Auth::Policy.new(@profiles)
    queue = InfoDash::Jobs::Queue.new(@database, clock: clock)
    worker_pool = Struct.new(:worker_count, :active_count).new(3, 1)
    scheduler = Struct.new(:last_tick_at).new(clock.now)
    diagnostics = InfoDash::Diagnostics::Service.new(
      policy: policy,
      runtime_states: @runtime_states,
      attempts: @attempts,
      worker_pool: worker_pool,
      scheduler: scheduler,
      queue: queue,
      clock: clock
    )
    InfoDash::API.build(
      token_verifier: InfoDash::Auth::TokenVerifier.new(token_repository),
      policy: policy,
      readiness: -> { {"configuration" => true, "database" => true} },
      diagnostics: diagnostics
    )
  end

  def authorize(raw)
    header "Authorization", "Bearer #{raw}"
  end

  it "paginates safe linked-source attempt summaries with a stable cursor" do
    authorize(read_token)

    get "/v1/profiles/home/sources/weather-feed/attempts", limit: 1

    expect(last_response.status).to eq(200)
    first = json
    expect(first.fetch("items").length).to eq(1)
    expect(first.dig("items", 0)).to include(
      "outcome" => "failure",
      "error_code" => "provider_unavailable"
    )
    expect(first.fetch("next_cursor")).to be_a(String)
    expect(JSON.generate(first)).not_to include("stages", "response_body", "Bearer")

    get "/v1/profiles/home/sources/weather-feed/attempts",
      limit: 1,
      cursor: first.fetch("next_cursor")

    expect(last_response.status).to eq(200)
    expect(json.dig("items", 0, "id")).not_to eq(first.dig("items", 0, "id"))
  end

  it "shows only reader-safe stages to readers and all sanitized stages to admins" do
    attempt_id = @database[:fetch_attempts].max(:id)
    authorize(read_token)
    get "/v1/profiles/home/sources/weather-feed/attempts/#{attempt_id}"

    expect(last_response.status).to eq(200)
    expect(json.fetch("stages").map { |stage| stage.fetch("name") }).to eq(["summary"])

    authorize(admin_token)
    get "/v1/profiles/home/sources/weather-feed/attempts/#{attempt_id}"

    expect(last_response.status).to eq(200)
    expect(json.fetch("stages").map { |stage| stage.fetch("name") }).to eq(%w[fetch summary])
  end

  it "protects installation-wide runtime details with admin capability" do
    authorize(read_token)
    get "/v1/admin/runtime"
    expect(last_response.status).to eq(403)

    authorize(admin_token)
    get "/v1/admin/runtime"
    expect(last_response.status).to eq(200)
    expect(json).to include("worker_count" => 3, "active_workers" => 1)
  end

  it "rejects malformed cursors and limits with a stable validation envelope" do
    authorize(read_token)

    get "/v1/profiles/home/sources/weather-feed/attempts", cursor: "not-a-cursor"
    expect(last_response.status).to eq(422)
    expect(json.dig("error", "code")).to eq("invalid_request")

    get "/v1/profiles/home/sources/weather-feed/attempts", limit: 101
    expect(last_response.status).to eq(422)
    expect(json.dig("error", "code")).to eq("invalid_request")
  end

  it "does not reveal whether an inaccessible source exists" do
    authorize(read_token)
    get "/v1/profiles/private/sources/weather-feed/attempts"
    hidden_profile = last_response.body

    get "/v1/profiles/home/sources/private-feed/attempts"

    expect(last_response.status).to eq(403)
    expect(last_response.body).to eq(hidden_profile)
  end
end
