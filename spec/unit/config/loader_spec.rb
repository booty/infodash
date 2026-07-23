# frozen_string_literal: true

require "spec_helper"

# Protect the security boundary from YAML text to immutable typed values,
# including the guarantee that plaintext tokens disappear after loading.
RSpec.describe InfoDash::Config::Loader do
  subject(:loader) { described_class.new }

  it "returns deeply immutable typed configuration" do
    config = loader.load(
      config_path: fixture("config/valid.yml"),
      secrets_path: fixture("config/valid-secrets.yml")
    )

    expect(config.worker_count).to eq(3)
    expect(config.profiles.map(&:id)).to eq(["home"])
    expect(config.sources.first.id).to eq("weather-feed")
    expect(config.sources.first.settings).to eq("url" => "https://example.test/weather.xml")
    expect(config).to be_frozen
    expect(config.sources).to be_frozen
    expect(config.sources.first.settings).to be_frozen
  end

  it "hashes tokens without retaining plaintext" do
    plaintext = "a" * 64
    config = loader.load(
      config_path: fixture("config/valid.yml"),
      secrets_path: fixture("config/valid-secrets.yml")
    )

    expect(config.tokens.first.digest).to eq(Digest::SHA256.hexdigest(plaintext))
    expect(config.inspect).not_to include(plaintext)
  end

  it "reports schema and semantic errors together" do
    expect {
      loader.load(
        config_path: fixture("config/invalid.yml"),
        secrets_path: fixture("config/valid-secrets.yml")
      )
    }.to raise_error(InfoDash::Config::Invalid) { |error|
      expect(error.errors).to include(
        a_hash_including(path: "/worker_count", code: "minimum"),
        a_hash_including(path: "/profile_sources/0/source", code: "unknown_reference"),
        a_hash_including(path: "/tokens/0/secret", code: "unknown_secret")
      )
    }
  end

  it "rejects YAML aliases and object tags" do
    expect {
      loader.load(
        config_path: fixture("config/unsafe.yml"),
        secrets_path: fixture("config/valid-secrets.yml")
      )
    }.to raise_error(InfoDash::Config::Invalid, /safe YAML/)
  end
end
