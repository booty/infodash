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
      readiness: -> { {"configuration" => true, "database" => true} }
    )
  end
  # Committee 5.6 intentionally rejects OpenAPI 3.1. The source contract remains
  # 3.1; changing only the version in memory supplies Committee a compatible 3.0
  # view of the same paths and response schemas. Duplicating a second spec file
  # was rejected because the two documents could drift.
  let(:schema) do
    document = YAML.safe_load_file(File.expand_path("../../openapi/openapi.yml", __dir__), aliases: true)
    compatibility_document = document.merge("openapi" => "3.0.3")
    Committee::Drivers.load_from_data(
      compatibility_document,
      parser_options: {strict_reference_validation: true}
    )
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
end
