# frozen_string_literal: true

require "spec_helper"

# Repositories are the only SQL boundary. These examples verify their immutable
# records, relational constraints, and non-destructive configuration semantics.
RSpec.describe "core repositories", type: :integration do
  let(:clock) { -> { Time.utc(2026, 7, 22, 12, 0, 0) } }
  let(:profile) { InfoDash::ProfileConfig.new(id: "home", name: "Home") }
  let(:source) do
    InfoDash::SourceConfig.new(
      id: "weather-feed",
      type: "feed",
      enabled: true,
      schedule: {"interval_seconds" => 900}.freeze,
      retention: {"seconds" => 86_400}.freeze,
      settings: {"url" => "https://example.test/feed"}.freeze,
      secret_refs: [].freeze
    )
  end
  let(:token) do
    InfoDash::TokenConfig.new(
      name: "home-read",
      digest: Digest::SHA256.hexdigest("a" * 64),
      capabilities: ["read"].freeze,
      profiles: ["home"].freeze
    )
  end

  it "round-trips profiles and sources as frozen UTC records" do
    with_repositories do |profiles, sources, _tokens|
      profiles.upsert_all([profile])
      sources.upsert_all([source])

      stored_profile = profiles.find("home")
      stored_source = sources.find("weather-feed")
      expect(stored_profile.name).to eq("Home")
      expect(stored_source.settings).to eq("url" => "https://example.test/feed")
      expect(stored_source.created_at).to eq(clock.call)
      expect(stored_source.created_at).to be_utc
      expect(stored_profile).to be_frozen
      expect(stored_source.settings).to be_frozen
    end
  end

  it "replaces links without deleting a shared source" do
    with_repositories do |profiles, sources, _tokens|
      profiles.upsert_all([profile])
      sources.upsert_all([source])
      profiles.replace_all_links([{"profile" => "home", "source" => "weather-feed"}])
      expect(profiles.linked?(profile_id: "home", source_id: "weather-feed")).to be(true)

      profiles.replace_all_links([])
      expect(profiles.linked?(profile_id: "home", source_id: "weather-feed")).to be(false)
      expect(sources.find("weather-feed")).not_to be_nil
    end
  end

  it "enforces link uniqueness in SQLite" do
    with_repositories do |profiles, sources, _tokens, database|
      profiles.upsert_all([profile])
      sources.upsert_all([source])
      database[:profile_sources].insert(profile_id: "home", source_id: "weather-feed")

      expect {
        database[:profile_sources].insert(profile_id: "home", source_id: "weather-feed")
      }.to raise_error(Sequel::UniqueConstraintViolation)
    end
  end

  it "disables missing sources without deleting them" do
    with_repositories do |_profiles, sources, _tokens|
      sources.upsert_all([source])
      sources.disable_missing([])

      expect(sources.find("weather-feed").enabled).to be(false)
    end
  end

  it "replaces token capabilities and grants without plaintext" do
    with_repositories do |profiles, _sources, tokens|
      profiles.upsert_all([profile])
      tokens.replace_all([token])

      stored = tokens.find_by_digest(token.digest)
      expect(stored.name).to eq("home-read")
      expect(stored.capabilities).to eq(["read"])
      expect(stored.profiles).to eq(["home"])
      expect(stored.inspect).not_to include("a" * 64)
      expect(stored).to be_frozen
    end
  end

  def with_repositories
    with_test_database do |database|
      profiles = InfoDash::Repositories::ProfileRepository.new(database, clock: clock)
      sources = InfoDash::Repositories::SourceRepository.new(database, clock: clock)
      tokens = InfoDash::Repositories::TokenRepository.new(database, clock: clock)
      yield profiles, sources, tokens, database
    end
  end
end
