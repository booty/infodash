# frozen_string_literal: true

require "fileutils"
require "tmpdir"

# Use real SQLite for behavior fakes cannot reproduce: foreign keys, conflicts,
# transactions, and WAL. File backing is required because :memory: has different
# journal semantics.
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
    # The helper owns this exact mkdtemp directory, so cleanup is both safe and
    # necessary even when an example raises midway through a transaction.
    FileUtils.remove_entry(directory) if directory && File.exist?(directory)
  end
end
