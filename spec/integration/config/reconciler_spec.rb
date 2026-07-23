# frozen_string_literal: true

require "spec_helper"

# Reconciliation tests use real constraints and transactions because the core
# promise is atomic desired-state activation, including rollback behavior.
RSpec.describe InfoDash::Config::Reconciler, type: :integration do
  let(:clock) { -> { Time.utc(2026, 7, 22, 12) } }

  def loaded_config
    InfoDash::Config::Loader.new.load(
      config_path: fixture("config/valid.yml"),
      secrets_path: fixture("config/valid-secrets.yml")
    )
  end

  it "is idempotent and replaces links and token metadata exactly" do
    with_test_database do |database|
      profiles = InfoDash::Repositories::ProfileRepository.new(database, clock: clock)
      sources = InfoDash::Repositories::SourceRepository.new(database, clock: clock)
      tokens = InfoDash::Repositories::TokenRepository.new(database, clock: clock)
      reconciler = described_class.new(database:, profiles:, sources:, tokens:)
      config = loaded_config

      2.times { reconciler.call(config) }

      expect(profiles.all.map(&:id)).to eq(["home"])
      expect(sources.all.map(&:id)).to eq(["weather-feed"])
      expect(profiles.linked?(profile_id: "home", source_id: "weather-feed")).to be(true)
      expect(tokens.find_by_digest(config.tokens.first.digest).name).to eq("home-read")

      changed = config.with(profile_sources: [].freeze, tokens: [].freeze)
      reconciler.call(changed)

      expect(profiles.linked?(profile_id: "home", source_id: "weather-feed")).to be(false)
      expect(tokens.find_by_digest(config.tokens.first.digest)).to be_nil
    end
  end

  it "disables removed sources without deleting their metadata" do
    with_test_database do |database|
      profiles = InfoDash::Repositories::ProfileRepository.new(database, clock: clock)
      sources = InfoDash::Repositories::SourceRepository.new(database, clock: clock)
      reconciler = described_class.new(
        database: database,
        profiles: profiles,
        sources: sources,
        tokens: InfoDash::Repositories::TokenRepository.new(database, clock: clock)
      )
      config = loaded_config

      reconciler.call(config)
      reconciler.call(config.with(sources: [].freeze, profile_sources: [].freeze))

      expect(sources.find("weather-feed")).not_to be_nil
      expect(sources.find("weather-feed").enabled).to be(false)
    end
  end

  it "rolls back the complete activation when a stable source changes type" do
    with_test_database do |database|
      profiles = InfoDash::Repositories::ProfileRepository.new(database, clock: clock)
      sources = InfoDash::Repositories::SourceRepository.new(database, clock: clock)
      tokens = InfoDash::Repositories::TokenRepository.new(database, clock: clock)
      reconciler = described_class.new(database:, profiles:, sources:, tokens:)
      config = loaded_config
      reconciler.call(config)
      changed_source = config.sources.first.with(type: "sensor")
      renamed_profile = config.profiles.first.with(name: "Renamed")

      expect do
        reconciler.call(config.with(sources: [changed_source].freeze, profiles: [renamed_profile].freeze))
      end.to raise_error(InfoDash::Repositories::SourceTypeChanged)

      expect(profiles.find("home").name).to eq("Home")
      expect(sources.find("weather-feed").type).to eq("feed")
    end
  end
end
