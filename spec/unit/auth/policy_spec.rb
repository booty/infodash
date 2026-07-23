# frozen_string_literal: true

require "spec_helper"

# Prove authorization ordering and, critically, that different private-resource
# failures remain indistinguishable to callers.
RSpec.describe InfoDash::Auth::Policy do
  let(:links) do
    Class.new do
      def linked?(profile_id:, source_id:)
        profile_id == "home" && source_id == "weather-feed"
      end
    end.new
  end
  subject(:policy) { described_class.new(links) }

  it "requires capability, profile grant, and source link" do
    context = InfoDash::API::RequestContext.new("display", ["read"], ["home"])

    expect do
      policy.authorize!(context, capability: "read", profile_id: "home", source_id: "weather-feed")
    end.not_to raise_error
    expect do
      policy.authorize!(context, capability: "admin")
    end.to raise_error(InfoDash::Auth::Forbidden, "Insufficient grant")
  end

  it "uses the same public error for missing profile grants and source links" do
    context = InfoDash::API::RequestContext.new("display", ["read"], ["home"])

    errors = [
      -> { policy.authorize!(context, capability: "read", profile_id: "private") },
      -> { policy.authorize!(context, capability: "read", profile_id: "home", source_id: "private-feed") }
    ].map do |operation|
      operation.call
    rescue InfoDash::Auth::Forbidden => error
      error.message
    end

    expect(errors).to eq(["Insufficient grant", "Insufficient grant"])
  end
end
