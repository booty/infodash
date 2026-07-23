# frozen_string_literal: true

require "spec_helper"

# This is the smallest Rack/Roda contract: supervisors need a detail-free probe
# even before configuration, database readiness, or authentication succeeds.
RSpec.describe "GET /health/live", type: :request do
  it "returns a detail-free liveness response" do
    get "/health/live"

    expect(last_response.status).to eq(200)
    expect(JSON.parse(last_response.body)).to eq("status" => "ok")
  end
end
