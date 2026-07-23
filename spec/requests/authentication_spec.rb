# frozen_string_literal: true

require "spec_helper"

# Exercise authentication through Rack headers and the real error renderer. Unit
# verifier tests alone would not catch route wiring or 401/403 mapping mistakes.
RSpec.describe "API authentication", type: :request do
  let(:raw_token) { "a" * 64 }
  let(:digest) { Digest::SHA256.hexdigest(raw_token) }
  let(:record) do
    InfoDash::Repositories::TokenRecord.new(
      name: "display",
      digest: digest,
      capabilities: ["read"].freeze,
      profiles: ["home"].freeze,
      created_at: Time.utc(2026, 7, 22),
      updated_at: Time.utc(2026, 7, 22)
    ).freeze
  end
  # A complete in-memory boundary fake is sufficient here; SQLite behavior is
  # covered separately, while this spec focuses on HTTP authentication outcomes.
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
      readiness: -> { {"configuration" => true, "database" => true} }
    )
  end

  it "distinguishes missing and invalid credentials from insufficient grants" do
    get "/v1/health/ready"
    expect(last_response.status).to eq(401)
    expect(json).to eq("error" => {"code" => "unauthorized", "message" => "Invalid bearer token"})

    header "Authorization", "Bearer invalid"
    get "/v1/health/ready"
    expect(last_response.status).to eq(401)
    expect(json).to eq("error" => {"code" => "unauthorized", "message" => "Invalid bearer token"})

    header "Authorization", "Bearer #{raw_token}"
    get "/v1/health/ready"
    expect(last_response.status).to eq(403)
    expect(json).to eq("error" => {"code" => "forbidden", "message" => "Insufficient grant"})
  end
end
