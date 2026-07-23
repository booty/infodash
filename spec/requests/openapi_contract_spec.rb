# frozen_string_literal: true

require "committee"
require "spec_helper"
require "yaml"

# Committee validates real Rack responses against the normative client schemas.
# https://github.com/interagent/committee
RSpec.describe "OpenAPI response contract", type: :request do
  let(:raw_token) { "a" * 64 }
  let(:record) do
    InfoDash::Repositories::TokenRecord.new(
      name: "operator",
      digest: Digest::SHA256.hexdigest(raw_token),
      capabilities: ["admin"].freeze,
      profiles: ["home"].freeze,
      created_at: Time.utc(2026, 7, 22),
      updated_at: Time.utc(2026, 7, 22)
    ).freeze
  end
  let(:tokens) do
    Class.new do
      def initialize(record)
        @record = record
      end

      def find_by_digest(digest)
        @record if digest == @record.digest
      end
    end.new(record)
  end
  let(:api) do
    InfoDash::API.build(
      token_verifier: InfoDash::Auth::TokenVerifier.new(tokens),
      policy: InfoDash::Auth::Policy.new(instance_double(InfoDash::Repositories::ProfileRepository)),
      readiness: -> { {"configuration" => true, "database" => true} },
      diagnostics: Class.new do
        def admin_runtime(context:)
          {
            worker_count: 3,
            active_workers: 1,
            scheduler_last_tick_at: "2026-07-22T12:00:00.000Z",
            queued_jobs: 2,
            leased_jobs: 1,
            observed_at: "2026-07-22T12:00:00.000Z"
          }
        end

        def attempt_list(**)
          {
            items: [{
              id: 1,
              outcome: "failure",
              error_code: "provider_unavailable",
              duration_ms: 25,
              started_at: "2026-07-22T12:00:00.000Z"
            }],
            next_cursor: nil
          }
        end

        def source_status(**)
          {
            source_id: "weather-feed",
            last_success_at: nil,
            last_attempt_at: "2026-07-22T12:00:00.000Z",
            next_run_at: "2026-07-22T12:01:00.000Z",
            consecutive_failures: 1,
            attention_code: nil
          }
        end

        def attempt_detail(**)
          {
            id: 1,
            outcome: "failure",
            error_code: "provider_unavailable",
            duration_ms: 25,
            started_at: "2026-07-22T12:00:00.000Z",
            correlation_id: "corr-1",
            classification: "transient",
            error_message: "Provider unavailable",
            http_status: 503,
            bytes_received: nil,
            items_processed: nil,
            completed_at: "2026-07-22T12:00:00.025Z",
            stages: []
          }
        end
      end.new
    )
  end
  # Committee 5.6 intentionally rejects OpenAPI 3.1. The source contract remains
  # 3.1; changing only the version in memory supplies Committee a compatible 3.0
  # view of the same paths and response schemas. Duplicating a second spec file
  # was rejected because the two documents could drift.
  let(:document) do
    YAML.safe_load_file(File.expand_path("../../openapi/openapi.yml", __dir__), aliases: true)
  end
  let(:schema) do
    compatibility_document = committee_compatibility(document).merge("openapi" => "3.0.3")
    Committee::Drivers.load_from_data(
      compatibility_document,
      parser_options: {strict_reference_validation: true}
    )
  end

  def committee_compatibility(value)
    case value
    when Hash
      converted = value.to_h { |key, nested| [key, committee_compatibility(nested)] }
      if converted["type"].is_a?(Array) && converted["type"].include?("null")
        converted["type"] = (converted["type"] - ["null"]).first
        converted["nullable"] = true
      end
      converted
    when Array
      value.map { |nested| committee_compatibility(nested) }
    else
      value
    end
  end
  let(:app) do
    Committee::Middleware::ResponseValidation.new(
      api,
      schema: schema,
      strict: true,
      raise: true
    )
  end

  it "validates liveness and authenticated readiness responses" do
    get "/health/live"
    expect(last_response.status).to eq(200)

    header "Authorization", "Bearer #{raw_token}"
    get "/v1/health/ready"
    expect(last_response.status).to eq(200)
  end

  it "validates documented authentication errors" do
    get "/v1/health/ready"

    expect(last_response.status).to eq(401)
  end

  it "validates administrator runtime and reader attempt-list responses" do
    expect(document.fetch("paths")).to include(
      "/v1/admin/runtime",
      "/v1/profiles/{profile_id}/sources/{source_id}/status",
      "/v1/profiles/{profile_id}/sources/{source_id}/attempts",
      "/v1/profiles/{profile_id}/sources/{source_id}/attempts/{attempt_id}"
    )

    header "Authorization", "Bearer #{raw_token}"

    get "/v1/admin/runtime"
    expect(last_response.status).to eq(200)

    get "/v1/profiles/home/sources/weather-feed/attempts"
    expect(last_response.status).to eq(200)

    get "/v1/profiles/home/sources/weather-feed/status"
    expect(last_response.status).to eq(200)

    get "/v1/profiles/home/sources/weather-feed/attempts/1"
    expect(last_response.status).to eq(200)
  end

  it "uses JSON Schema nullability in the normative OpenAPI 3.1 schemas" do
    source_status = document.dig("components", "schemas", "SourceStatus")
    response = {
      "source_id" => "weather-feed",
      "last_success_at" => nil,
      "last_attempt_at" => nil,
      "next_run_at" => nil,
      "consecutive_failures" => 0,
      "attention_code" => nil
    }

    expect(JSONSchemer.schema(source_status).valid?(response)).to be(true)
  end
end
