# frozen_string_literal: true

require "fileutils"
require "sequel"

# UTC conversion is global so DateTime columns do not inherit the Mac/Pi zone.
# https://sequel.jeremyevans.net/rdoc/files/doc/timezones_rdoc.html
Sequel.extension :migration
Sequel.datetime_class = Time
Sequel.default_timezone = :utc

module InfoDash
  module Database
    MIGRATIONS_PATH = File.expand_path("../../db/migrate", __dir__)

    module_function

    # WAL permits readers while one writer commits—appropriate for API reads plus
    # bounded workers. PostgreSQL would improve multi-process concurrency but add
    # an external service the Phase 1 Pi does not need.
    # https://www.sqlite.org/wal.html
    def connect(path:, max_connections: 8)
      FileUtils.mkdir_p(File.dirname(File.expand_path(path)))
      database = Sequel.sqlite(path, max_connections: max_connections, timeout: 5_000)
      # SQLite leaves foreign keys off by default. NORMAL is SQLite's documented
      # WAL balance between durability and unnecessary fsync cost.
      # https://www.sqlite.org/pragma.html#pragma_foreign_keys
      # https://www.sqlite.org/pragma.html#pragma_synchronous
      database.run("PRAGMA foreign_keys = ON")
      database.run("PRAGMA journal_mode = WAL")
      database.run("PRAGMA synchronous = NORMAL")
      database
    end

    # Versioned migrations preserve deploy history; repository-side auto-creation
    # would make schema changes implicit. Plan migrations use grouped numbers
    # (001 foundation, 010 jobs, 011 attempts), so explicitly permit reserved gaps
    # rather than creating empty placeholder files.
    # https://sequel.jeremyevans.net/rdoc/files/doc/migration_rdoc.html
    def migrate(database, directory: MIGRATIONS_PATH)
      Sequel::Migrator.run(database, directory, allow_missing_migration_files: true)
    end
  end
end
