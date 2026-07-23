source "https://rubygems.org"

ruby "4.0.6"

# Runtime choices intentionally keep InfoDash a small Rack modular monolith.
# Roda provides routing without bringing an ORM, jobs, or a view layer; Sequel
# and SQLite keep persistence explicit and deployable as one file. See the full
# rationale in docs/decisions/001-modular-monolith.md.
gem "committee", "~> 5.6"
gem "json_schemer", "~> 2.5"
gem "puma", "~> 8.0"
gem "roda", "~> 3.105"
gem "sequel", "~> 5.106"
gem "sqlite3", "~> 2.9"

group :development, :test do
  # Keep test and style tools out of the Pi's production dependency graph.
  # Rack::Test exercises the Rack boundary without binding a TCP port; the
  # completion smoke test separately covers a real Puma process.
  gem "rack-test", "~> 2.2"
  gem "rake", "~> 13.4"
  gem "rspec", "~> 3.13"
  gem "standard", "~> 1.55", require: false
end
