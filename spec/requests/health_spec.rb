# frozen_string_literal: true

require "spec_helper"

# Readiness semantics belong at the request boundary because both the component
# payload and the 200/503 status are part of the public API contract.
RSpec.describe "health endpoints", type: :request do
  let(:raw_token) { "a" * 64 }
  let(:digest) { Digest::SHA256.hexdigest(raw_token) }
  # Mutating this test-owned probe result models a component changing after boot;
  # production receives a callable for the same request-time behavior.
  let(:components) { {"configuration" => true, "database" => true} }
  let(:record) do
    InfoDash::Repositories::TokenRecord.new(
      name: "operator",
      digest: digest,
      capabilities: ["admin"].freeze,
      profiles: ["home"].freeze,
      created_at: Time.utc(2026, 7, 22),
      updated_at: Time.utc(2026, 7, 22)
    ).freeze
  end
  let(:token_repository) do
    Class.new do
      def initialize(record)
        @record = record
      end

      def find_by_digest(digest)
        @record if digest == @record.digest
      end
    end.new(record)
  end
  let(:links) { instance_double(InfoDash::Repositories::ProfileRepository) }
  let(:app) do
    InfoDash::API.build(
      token_verifier: InfoDash::Auth::TokenVerifier.new(token_repository),
      policy: InfoDash::Auth::Policy.new(links),
      readiness: -> { components }
    )
  end

  before { header "Authorization", "Bearer #{raw_token}" }

  it "reports readiness to administrators" do
    get "/v1/health/ready"

    expect(last_response.status).to eq(200)
    expect(json).to eq(
      "status" => "ready",
      "components" => {"configuration" => "ok", "database" => "ok"}
    )
  end

  it "returns service unavailable when a required component is unhealthy" do
    components["database"] = false

    get "/v1/health/ready"

    expect(last_response.status).to eq(503)
    expect(json).to eq(
      "status" => "not_ready",
      "components" => {"configuration" => "ok", "database" => "unavailable"}
    )
  end
end
