# frozen_string_literal: true

require "spec_helper"

# Keep cryptographic/header edge cases isolated from Rack routing. The repository
# fake implements the complete one-method boundary used by TokenVerifier.
RSpec.describe InfoDash::Auth::TokenVerifier do
  let(:raw_token) { "a" * 64 }
  let(:digest) { Digest::SHA256.hexdigest(raw_token) }
  let(:record) do
    InfoDash::Repositories::TokenRecord.new(
      name: "wall-display",
      digest: digest,
      capabilities: ["read"].freeze,
      profiles: ["home"].freeze,
      created_at: Time.utc(2026, 7, 22),
      updated_at: Time.utc(2026, 7, 22)
    ).freeze
  end
  let(:repository) do
    Class.new do
      def initialize(record)
        @record = record
      end

      def find_by_digest(digest)
        @record if @record.digest == digest
      end
    end.new(record)
  end

  subject(:verifier) { described_class.new(repository) }

  it "returns an immutable request context for a valid bearer token" do
    context = verifier.verify_authorization("Bearer #{raw_token}")

    expect(context).to eq(InfoDash::API::RequestContext.new("wall-display", ["read"], ["home"]))
    expect(context).to be_frozen
    expect(context.capabilities).to be_frozen
    expect(context.profiles).to be_frozen
  end

  it "rejects missing, malformed, duplicated, and invalid credentials identically" do
    [nil, "Basic #{raw_token}", "Bearer one,two", "Bearer wrong"].each do |header|
      expect { verifier.verify_authorization(header) }
        .to raise_error(InfoDash::Auth::Unauthorized, "Invalid bearer token")
    end
  end
end
