# frozen_string_literal: true

require "spec_helper"

# Connection settings are runtime guarantees, not implementation trivia: losing
# WAL or foreign keys changes concurrency and integrity behavior on the Pi.
RSpec.describe InfoDash::Database, type: :integration do
  it "opens SQLite with the required safety settings" do
    with_test_database(migrate: false) do |database|
      expect(database.fetch("PRAGMA journal_mode").get(:journal_mode)).to eq("wal")
      expect(database.fetch("PRAGMA foreign_keys").get(:foreign_keys)).to eq(1)
      expect(database.fetch("PRAGMA synchronous").get(:synchronous)).to eq(1)
      expect(database.pool.max_size).to eq(8)
    end
  end

  it "migrates the complete core schema" do
    with_test_database do |database|
      expect(database.tables).to include(
        :profiles,
        :sources,
        :profile_sources,
        :api_tokens,
        :token_capabilities,
        :token_profile_grants,
        :jobs,
        :source_runtime_states,
        :fetch_attempts,
        :fetch_attempt_stages
      )
      expect(database[:schema_info].get(:version)).to eq(11)
      expect(
        Sequel::Migrator.is_current?(
          database,
          InfoDash::Database::MIGRATIONS_PATH,
          allow_missing_migration_files: true
        )
      ).to be(true)
    end
  end
end
