# InfoDash Foundation and Configuration Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Produce a runnable Roda service with validated YAML configuration, the core SQLite schema, shared profile/source metadata, token grants, health endpoints, and an OpenAPI baseline.

**Architecture:** A small composition root loads immutable configuration, opens one Sequel connection pool in WAL mode, migrates the database, reconciles configured identities, and injects repositories and policies into Roda. Routes perform transport and authorization only.

**Tech Stack:** Ruby 4.0.6, Roda 3.105, Sequel 5.106, SQLite3 2.9, Puma 8.0, JSONSchemer 2.5, Committee 5.6, RSpec 3.13, Rack::Test 2.2, Standard 1.55.

## Global Constraints

- Target Raspberry Pi 5 with 8 GB RAM and direct macOS development.
- Use one process and one SQLite database in WAL mode.
- Keep YAML authoritative and require validation plus restart for activation.
- Store timestamps in UTC and expose RFC 3339 values.
- Never persist or log plaintext tokens.
- Keep routes, policies, repositories, and configuration parsing in separate files.
- Use dependency injection for clocks, repositories, and configuration.

---

### Task 1: Runtime Skeleton and Quality Gates

**Files:**
- Create: `.ruby-version`
- Create: `Gemfile`
- Create: `Rakefile`
- Create: `config.ru`
- Create: `bin/infodash`
- Create: `lib/infodash.rb`
- Create: `lib/infodash/api.rb`
- Create: `spec/spec_helper.rb`
- Create: `spec/requests/liveness_spec.rb`

**Interfaces:**
- Consumes: none.
- Produces: `InfoDash::API`, Rack-compatible `.app`, and the standard test/lint commands used by every later task.

- [ ] **Step 1: Pin the runtime and dependencies**

```ruby
# Gemfile
source "https://rubygems.org"
ruby "4.0.6"

gem "committee", "~> 5.6"
gem "json_schemer", "~> 2.5"
gem "puma", "~> 8.0"
gem "roda", "~> 3.105"
gem "sequel", "~> 5.106"
gem "sqlite3", "~> 2.9"

group :development, :test do
  gem "rack-test", "~> 2.2"
  gem "rake", "~> 13.4"
  gem "rspec", "~> 3.13"
  gem "standard", "~> 1.55", require: false
end
```

Set `.ruby-version` to exactly `4.0.6`. Run `bundle lock --add-platform ruby arm64-linux x86_64-darwin arm64-darwin` after `bundle install` so the lockfile covers development and production.

- [ ] **Step 2: Write the failing liveness request test**

```ruby
# spec/requests/liveness_spec.rb
require "spec_helper"

RSpec.describe "GET /health/live" do
  it "returns a detail-free liveness response" do
    get "/health/live"

    expect(last_response.status).to eq(200)
    expect(JSON.parse(last_response.body)).to eq("status" => "ok")
  end
end
```

Run: `bundle exec rspec spec/requests/liveness_spec.rb`

Expected: FAIL because `InfoDash::API` and the Rack test application do not exist.

- [ ] **Step 3: Add the minimal Rack application and executable**

```ruby
# lib/infodash/api.rb
module InfoDash
  class API < Roda
    plugin :json

    route do |r|
      r.get "health", "live" do
        {status: "ok"}
      end

      r.on do
        response.status = 404
        {error: {code: "not_found", message: "Route not found"}}
      end
    end
  end
end
```

```ruby
# lib/infodash.rb
require "json"
require "roda"
require_relative "infodash/api"
```

```ruby
# config.ru
require_relative "lib/infodash"
run InfoDash::API.freeze.app
```

`bin/infodash` must require Bundler, dispatch `server` to `Puma::Launcher` through `Rack::Builder.parse_file("config.ru")`, print usage for unknown commands, and exit `64` for usage errors. Keep command dispatch in a method so later tasks can add `config validate`, `db migrate`, `restore`, and `purge` without replacing the executable.

- [ ] **Step 4: Add repeatable quality commands and make the test pass**

```ruby
# Rakefile
require "rspec/core/rake_task"

RSpec::Core::RakeTask.new(:spec)
task default: :spec

desc "Run Standard Ruby"
task :lint do
  sh "bundle exec standardrb"
end
```

Configure `spec/spec_helper.rb` with `Rack::Test::Methods`, `app { InfoDash::API.app }`, JSON helpers, random spec ordering, and a fixed test seed printed by RSpec.

Run: `bundle exec standardrb && bundle exec rspec spec/requests/liveness_spec.rb`

Expected: both commands exit zero; one example passes.

- [ ] **Step 5: Commit the runtime skeleton**

```bash
git add .ruby-version Gemfile Gemfile.lock Rakefile config.ru bin/infodash lib/infodash.rb lib/infodash/api.rb spec
git commit -m "chore: bootstrap InfoDash server"
```

### Task 2: Immutable Configuration Loading and Validation

**Files:**
- Create: `config/schema.json`
- Create: `config/examples/config.yml`
- Create: `config/examples/secrets.yml`
- Create: `lib/infodash/config/errors.rb`
- Create: `lib/infodash/config/loader.rb`
- Create: `lib/infodash/config/validator.rb`
- Create: `spec/unit/config/loader_spec.rb`
- Create: `spec/unit/config/validator_spec.rb`
- Create: `spec/fixtures/config/valid.yml`
- Create: `spec/fixtures/config/valid-secrets.yml`

**Interfaces:**
- Consumes: `JSONSchemer` and Ruby safe YAML parsing.
- Produces: `InfoDash::AppConfig` and `InfoDash::Config::Loader#load(config_path:, secrets_path:)`.

- [ ] **Step 1: Specify successful loading and aggregated validation errors**

```ruby
RSpec.describe InfoDash::Config::Loader do
  it "returns immutable typed configuration" do
    config = described_class.new.load(
      config_path: fixture("config/valid.yml"),
      secrets_path: fixture("config/valid-secrets.yml")
    )

    expect(config.worker_count).to eq(3)
    expect(config.profiles.map(&:id)).to eq(["home"])
    expect(config.sources.first.id).to eq("weather-feed")
    expect(config).to be_frozen
  end

  it "reports every schema and reference error" do
    expect { load_fixture("config/invalid.yml") }
      .to raise_error(InfoDash::Config::Invalid) { |error|
        expect(error.errors).to include(
          a_hash_including(path: "/worker_count", code: "minimum"),
          a_hash_including(path: "/profile_sources/0/source", code: "unknown_reference")
        )
      }
  end
end
```

Run: `bundle exec rspec spec/unit/config`

Expected: FAIL because the configuration classes do not exist.

- [ ] **Step 2: Define exact configuration value objects**

```ruby
module InfoDash
  ProfileConfig = Data.define(:id, :name)
  SourceConfig = Data.define(:id, :type, :enabled, :schedule, :retention, :settings, :secret_refs)
  TokenConfig = Data.define(:name, :digest, :capabilities, :profiles)
  BackupConfig = Data.define(:directory, :keep, :interval_seconds)
  AppConfig = Data.define(:environment, :database_path, :bind, :port,
    :worker_count, :profiles, :sources, :profile_sources, :tokens, :backup)
end
```

Every nested array/hash must be deeply frozen. Parse YAML with `YAML.safe_load_file(..., permitted_classes: [], aliases: false)` and reject symbol/object tags.

- [ ] **Step 3: Implement schema and semantic validation**

`config/schema.json` must require `environment`, `database_path`, `bind`, `port`, `worker_count`, `profiles`, `sources`, `profile_sources`, `tokens`, and `backup`; reject unknown top-level keys; constrain `worker_count` to `1..16`; require stable IDs matching `\A[a-z][a-z0-9-]{0,62}\z`; and model durations as positive integer seconds.

```ruby
module InfoDash
  module Config
    class Validator
      def initialize(schema: JSONSchemer.schema(Pathname("config/schema.json")))
        @schema = schema
      end

      def call(document)
        errors = @schema.validate(document).map do |error|
          {path: error.fetch("data_pointer"), code: error.fetch("type"), message: error.fetch("error")}
        end
        errors.concat(reference_errors(document))
        errors.sort_by { |error| [error[:path], error[:code]] }
      end
    end
  end
end
```

Semantic checks must cover duplicate IDs, unknown source/profile links, unknown token profile grants, duplicate links, secret references absent from `secrets.yml`, and tokens with empty capability/profile sets.

- [ ] **Step 4: Hash and discard plaintext tokens**

Use `Digest::SHA256.hexdigest(token)` because generated bearer tokens must contain at least 32 random bytes. Reject shorter token values during validation. Construct `TokenConfig` with only the digest and remove the plaintext secrets document from reachable configuration objects after loading.

Run: `bundle exec standardrb && bundle exec rspec spec/unit/config`

Expected: all configuration examples pass; invalid fixtures report stable sorted error objects.

- [ ] **Step 5: Commit configuration loading**

```bash
git add config lib/infodash/config lib/infodash.rb spec/unit/config spec/fixtures/config
git commit -m "feat: validate server configuration"
```

### Task 3: Core SQLite Schema and Repositories

**Files:**
- Create: `lib/infodash/database.rb`
- Create: `db/migrate/001_create_core_metadata.rb`
- Create: `lib/infodash/repositories/profile_repository.rb`
- Create: `lib/infodash/repositories/source_repository.rb`
- Create: `lib/infodash/repositories/token_repository.rb`
- Create: `spec/support/database.rb`
- Create: `spec/integration/database_spec.rb`
- Create: `spec/integration/repositories/core_repositories_spec.rb`

**Interfaces:**
- Consumes: validated `AppConfig#database_path`.
- Produces: `Database.connect`, `ProfileRepository`, `SourceRepository`, and `TokenRepository` used by auth and reconciliation.

- [ ] **Step 1: Specify WAL, foreign keys, and repository behavior**

```ruby
RSpec.describe InfoDash::Database do
  it "opens SQLite with required safety settings" do
    db = described_class.connect(path: test_database_path)

    expect(db.fetch("PRAGMA journal_mode").get(:journal_mode)).to eq("wal")
    expect(db.fetch("PRAGMA foreign_keys").get(:foreign_keys)).to eq(1)
    expect(db.pool.max_size).to eq(8)
  ensure
    db&.disconnect
  end
end
```

Repository integration tests must prove source/profile linking is unique, deleting a profile link does not delete a source, tokens expose digests but never plaintext, and all repository timestamps are UTC `Time` values.

Run: `bundle exec rspec spec/integration/database_spec.rb spec/integration/repositories/core_repositories_spec.rb`

Expected: FAIL because the connection and schema do not exist.

- [ ] **Step 2: Implement connection and migration policy**

```ruby
module InfoDash
  module Database
    module_function

    def connect(path:, max_connections: 8)
      db = Sequel.sqlite(path, max_connections:, timeout: 5_000)
      db.run("PRAGMA foreign_keys = ON")
      db.run("PRAGMA journal_mode = WAL")
      db.run("PRAGMA synchronous = NORMAL")
      db.extension :migration
      db
    end

    def migrate(db, directory: "db/migrate")
      Sequel::Migrator.run(db, directory)
    end
  end
end
```

The pool size is `worker_count + 5`, which reserves connections for Puma request threads, scheduler maintenance, and bootstrap while keeping the default at eight.

- [ ] **Step 3: Create the core migration**

`001_create_core_metadata.rb` creates `profiles`, `sources`, `profile_sources`, `api_tokens`, `token_capabilities`, and `token_profile_grants`. Use text stable IDs as primary keys for configured identities, foreign keys with explicit delete behavior, unique composite indexes for links and grants, UTC timestamp columns, an `enabled` flag, a JSON text settings column, and token digests without plaintext tokens.

```ruby
Sequel.migration do
  change do
    create_table(:profiles) do
      String :id, primary_key: true
      String :name, null: false
      DateTime :created_at, null: false
      DateTime :updated_at, null: false
    end

    create_table(:sources) do
      String :id, primary_key: true
      String :type, null: false
      TrueClass :enabled, null: false, default: true
      String :settings_json, text: true, null: false
      DateTime :created_at, null: false
      DateTime :updated_at, null: false
    end
  end
end
```

Add the remaining four tables in the same migration with foreign keys and unique indexes; do not rely on implicit cascades. `token_capabilities` contains one constrained capability row per token; `token_profile_grants` contains one profile row per token.

- [ ] **Step 4: Implement narrow repositories and make tests pass**

Repositories accept a `Sequel::Database` and injected clock, return frozen data objects/hashes, encode JSON canonically, and expose only required methods: `upsert`, `find`, `all`, `replace_links`, and `disable_missing` for profiles/sources; `replace_all` and `find_by_digest` for tokens.

Run: `bundle exec rake db:migrate APP_ENV=test && bundle exec rspec spec/integration`

Expected: migrations complete and all integration examples pass.

- [ ] **Step 5: Commit core persistence**

```bash
git add db lib/infodash/database.rb lib/infodash/repositories spec/support/database.rb spec/integration
git commit -m "feat: add core SQLite metadata"
```

### Task 4: Token Policy, Health, and Error Envelopes

**Files:**
- Create: `lib/infodash/auth/token_verifier.rb`
- Create: `lib/infodash/auth/policy.rb`
- Create: `lib/infodash/api/request_context.rb`
- Create: `lib/infodash/api/error_renderer.rb`
- Create: `lib/infodash/api/routes/health.rb`
- Create: `spec/unit/auth/token_verifier_spec.rb`
- Create: `spec/unit/auth/policy_spec.rb`
- Create: `spec/requests/health_spec.rb`
- Create: `spec/requests/authentication_spec.rb`

**Interfaces:**
- Consumes: `TokenRepository#find_by_digest` and profile/source link reads.
- Produces: `RequestContext`, `Policy#authorize!`, authenticated readiness, and stable JSON errors.

- [ ] **Step 1: Specify authentication and grant behavior**

```ruby
RSpec.describe InfoDash::Auth::Policy do
  it "requires capability, profile grant, and source link" do
    context = request_context(capabilities: ["read"], profiles: ["home"])

    expect { policy.authorize!(context, capability: "read", profile_id: "home", source_id: "weather-feed") }
      .not_to raise_error
    expect { policy.authorize!(context, capability: "admin") }
      .to raise_error(InfoDash::Auth::Forbidden, a_string_including("admin"))
  end
end
```

Request tests must distinguish missing/invalid credentials (`401`) from insufficient grants (`403`) and ensure neither response reveals whether an inaccessible profile/source exists.

- [ ] **Step 2: Implement timing-safe token verification**

Extract exactly one `Authorization: Bearer <token>` value, reject malformed schemes, hash the supplied token, retrieve the candidate by digest, and use `Rack::Utils.secure_compare` on equal-length digests before returning a frozen `RequestContext`.

```ruby
RequestContext = Data.define(:token_name, :capabilities, :profiles)

def verify(raw_token)
  supplied = Digest::SHA256.hexdigest(raw_token)
  record = @tokens.find_by_digest(supplied)
  raise Unauthorized, "Invalid bearer token" unless record
  raise Unauthorized, "Invalid bearer token" unless Rack::Utils.secure_compare(record.digest, supplied)

  RequestContext.new(record.name, record.capabilities.freeze, record.profiles.freeze).freeze
end
```

- [ ] **Step 3: Implement central policy and error mapping**

`Policy#authorize!` checks the capability, profile membership, and link predicate in that order but always raises the same public `Forbidden` message. `ErrorRenderer` maps validation to `422`, auth to `401/403`, conflicts to `409`, missing resources to `404`, and unknown exceptions to a correlation-bearing `500` without exception detail.

- [ ] **Step 4: Add health routes**

`GET /health/live` remains unauthenticated and detail-free. `GET /v1/health/ready` requires `admin` and returns component states for configuration and database in this plan. It returns `200` when all required components are healthy and `503` otherwise.

Run: `bundle exec standardrb && bundle exec rspec spec/unit/auth spec/requests`

Expected: all auth and health examples pass.

- [ ] **Step 5: Commit authentication and health**

```bash
git add lib/infodash/auth lib/infodash/api spec/unit/auth spec/requests
git commit -m "feat: enforce token profile grants"
```

### Task 5: Configuration Reconciliation, CLI, and OpenAPI Baseline

**Files:**
- Create: `lib/infodash/config/reconciler.rb`
- Create: `lib/infodash/boot.rb`
- Create: `openapi/openapi.yml`
- Create: `lib/tasks/database.rake`
- Create: `lib/tasks/openapi.rake`
- Modify: `bin/infodash`
- Modify: `Rakefile`
- Modify: `config.ru`
- Create: `spec/integration/config/reconciler_spec.rb`
- Create: `spec/requests/openapi_contract_spec.rb`
- Create: `docs/decisions/001-modular-monolith.md`

**Interfaces:**
- Consumes: configuration loader, core repositories, auth policy, and API.
- Produces: `Boot.call`, `config validate`, `db migrate`, reconciled desired state, and a validated `/v1` OpenAPI contract.

- [ ] **Step 1: Specify non-destructive reconciliation**

```ruby
RSpec.describe InfoDash::Config::Reconciler do
  it "disables removed sources without deleting rows or profile history" do
    reconcile(config_with_sources("feed-a"))
    reconcile(config_with_sources)

    expect(source_repository.find("feed-a").enabled).to be(false)
    expect(source_repository.find("feed-a")).not_to be_nil
  end
end
```

Also prove that repeated reconciliation is idempotent, source type cannot change under an existing stable ID, links are replaced exactly, and token metadata is replaced transactionally.

- [ ] **Step 2: Implement one-transaction reconciliation and boot**

```ruby
def call(config)
  @db.transaction do
    @profiles.upsert_all(config.profiles)
    @sources.upsert_all(config.sources)
    @sources.disable_missing(config.sources.map(&:id))
    @profiles.replace_all_links(config.profile_sources)
    @tokens.replace_all(config.tokens)
  end
end
```

`Boot.call` loads configuration, opens and migrates SQLite, reconciles desired state, constructs repositories/policies, injects them into the API, and returns a runtime object exposing `app`, `database`, and `shutdown`.

- [ ] **Step 3: Add administrative CLI commands**

`bin/infodash config validate --config PATH --secrets PATH` exits `0` and prints `configuration valid`, or exits `78` and prints one safe error per line. `bin/infodash db migrate` loads validated config, migrates, and prints the resulting schema version. `server` calls `Boot.call` before starting Puma.

- [ ] **Step 4: Define and validate the OpenAPI baseline**

Create OpenAPI 3.1 schemas for the standard error, liveness, readiness, bearer security, and `/v1` prefix. Add `rake openapi:validate` using `JSONSchemer.schema` and request specs using Committee response validation.

Run:

```bash
bundle exec standardrb
bundle exec rake db:migrate APP_ENV=test
bundle exec rake openapi:validate
bundle exec rspec
```

Expected: every command exits zero and the full suite has no failures.

- [ ] **Step 5: Record the architecture decision and commit**

ADR 001 records the modular monolith, Roda/Sequel/SQLite stack, single-process topology, alternatives, and consequences. It links to the approved design and is marked `Accepted`.

```bash
git add bin config.ru Rakefile lib/infodash/boot.rb lib/infodash/config/reconciler.rb lib/tasks openapi spec docs/decisions/001-modular-monolith.md
git commit -m "feat: boot reconciled server state"
```

## Plan 1 Completion Check

Start with the example configuration:

```bash
bundle exec ruby bin/infodash config validate --config config/examples/config.yml --secrets config/examples/secrets.yml
bundle exec ruby bin/infodash db migrate --config config/examples/config.yml --secrets config/examples/secrets.yml
bundle exec puma config.ru
```

Expected: validation succeeds, migration reports version `1`, Puma starts, `/health/live` returns `200`, authenticated `/v1/health/ready` returns `200`, and invalid/missing tokens return the documented envelope. Stop here; jobs and source data do not exist until later plans.
