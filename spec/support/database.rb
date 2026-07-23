# frozen_string_literal: true

require "fileutils"
require "tmpdir"

module DatabaseHelpers
  def with_test_database(migrate: true, max_connections: 8)
    directory = Dir.mktmpdir("infodash-db-")
    database = InfoDash::Database.connect(
      path: File.join(directory, "test.sqlite3"),
      max_connections: max_connections
    )
    InfoDash::Database.migrate(database) if migrate
    yield database
  ensure
    database&.disconnect
    FileUtils.remove_entry(directory) if directory && File.exist?(directory)
  end
end
