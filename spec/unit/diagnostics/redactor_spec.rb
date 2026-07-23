# frozen_string_literal: true

require "spec_helper"

# Redaction is tested independently from persistence so recursive behavior and
# URL handling cannot be weakened by a narrower stage allowlist.
RSpec.describe InfoDash::Diagnostics::Redactor do
  subject(:redactor) { described_class.new }

  it "redacts sensitive keys recursively and sanitizes URL query values" do
    value = redactor.call(
      "authorization" => "Bearer secret",
      "url" => "https://example.test/feed?api_key=secret&limit=20",
      "nested" => {"token" => "secret", "safe" => [{"password" => "secret"}]}
    )

    expect(value["authorization"]).to eq("[REDACTED]")
    expect(value["url"]).to eq("https://example.test/feed?api_key=%5BREDACTED%5D&limit=20")
    expect(value.dig("nested", "token")).to eq("[REDACTED]")
    expect(value.dig("nested", "safe", 0, "password")).to eq("[REDACTED]")
  end

  it "drops stage metadata outside the diagnostic allowlist" do
    metadata = redactor.stage_metadata(
      "url" => "https://example.test/feed?token=secret",
      "content_type" => "application/atom+xml",
      "bytes" => 120,
      "authorization" => "Bearer secret",
      "response_body" => "private"
    )

    expect(metadata).to eq(
      "url" => "https://example.test/feed?token=%5BREDACTED%5D",
      "content_type" => "application/atom+xml",
      "bytes" => 120
    )
  end
end
