# frozen_string_literal: true

require_relative "../infodash/cli"

# Rake delegates to the CLI service method so manual operations and automation
# cannot drift into separate migration behavior.
namespace :db do
  desc "Migrate the configured database"
  task :migrate do
    # Test defaults use committed fixtures and a disposable /tmp database. Other
    # environments require the operator's normal config paths or explicit vars.
    test_environment = ENV["APP_ENV"] == "test"
    config_path = ENV.fetch(
      "CONFIG_PATH",
      test_environment ? "spec/fixtures/config/valid.yml" : InfoDash::CLI::DEFAULT_CONFIG_PATH
    )
    secrets_path = ENV.fetch(
      "SECRETS_PATH",
      test_environment ? "spec/fixtures/config/valid-secrets.yml" : InfoDash::CLI::DEFAULT_SECRETS_PATH
    )
    version = InfoDash::CLI.migrate_database(config_path:, secrets_path:)
    puts "schema version #{version}"
  end
end
