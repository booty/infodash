# frozen_string_literal: true

require "fileutils"
require "sequel"

Sequel.extension :migration
Sequel.datetime_class = Time
Sequel.default_timezone = :utc

module InfoDash
  module Database
    MIGRATIONS_PATH = File.expand_path("../../db/migrate", __dir__)

    module_function

    def connect(path:, max_connections: 8)
      FileUtils.mkdir_p(File.dirname(File.expand_path(path)))
      database = Sequel.sqlite(path, max_connections: max_connections, timeout: 5_000)
      database.run("PRAGMA foreign_keys = ON")
      database.run("PRAGMA journal_mode = WAL")
      database.run("PRAGMA synchronous = NORMAL")
      database
    end

    def migrate(database, directory: MIGRATIONS_PATH)
      Sequel::Migrator.run(database, directory)
    end
  end
end
