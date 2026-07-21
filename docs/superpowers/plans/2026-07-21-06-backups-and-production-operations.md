# InfoDash Backups and Production Operations Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Make the completed vertical slices safe to operate on a Raspberry Pi through validated rotating backups, explicit restore/purge commands, structured logging, systemd packaging, final documentation, and acceptance verification.

**Architecture:** Backup and destructive administrative operations remain explicit services behind CLI commands. Production uses the same application entry point as macOS development. Core readiness is isolated from the provider-neutral optional AI client seam.

**Tech Stack:** Existing stack; SQLite online backup API, systemd, journal JSON logs, Ollama HTTP contract documentation, and the existing benchmark harness.

## Global Constraints

- Never overwrite a running database during restore.
- Keep application, configuration, secrets, database, and backups in distinct directories.
- Keep off-device transfer operator-managed.
- Use structured JSON in production and readable text in development.
- Keep Ollama optional and fail-soft; do not perform inference in Phase 1.
- Do not add a container deployment path in this phase.

---

### Task 1: Online Backup, Validation, and Rotation

**Files:**
- Create: `db/migrate/040_create_backup_records.rb`
- Create: `lib/infodash/backups/service.rb`
- Create: `lib/infodash/backups/validator.rb`
- Create: `lib/infodash/backups/rotation.rb`
- Create: `lib/infodash/repositories/backup_repository.rb`
- Create: `lib/infodash/jobs/handlers/create_backup.rb`
- Create: `spec/integration/backups/service_spec.rb`
- Create: `spec/integration/backups/rotation_spec.rb`

**Interfaces:**
- Consumes: live database, configured directory/keep count, clock, job queue.
- Produces: `BackupResult = Data.define(:path, :bytes, :started_at, :completed_at, :valid)` and scheduled `create_backup` jobs.

- [ ] **Step 1: Specify consistency and failed-file cleanup**

```ruby
it "creates a valid point-in-time backup while writes continue" do
  writer = start_fixture_writer
  result = service.call
  writer.stop

  expect(result.valid).to be(true)
  backup = Sequel.sqlite(result.path)
  expect(backup.fetch("PRAGMA integrity_check").get(:integrity_check)).to eq("ok")
  expect { InfoDash::Database.migrate(backup) }.not_to raise_error
ensure
  backup&.disconnect
end
```

Also test full disk/write failure leaves no final-named file, validation failure records failure, and rotation never deletes the newest valid backup.

- [ ] **Step 2: Create backup records migration**

Migration `040` stores path, status, bytes, started/completed timestamps, integrity result, schema version, safe error code, and timestamps. Index completion descending.

- [ ] **Step 3: Implement temp-to-final backup flow**

Create the backup in the configured directory using a same-filesystem temporary name with mode `0600`; invoke SQLite's online backup API; fsync/close; validate `PRAGMA integrity_check`, expected application tables, and schema version; atomically rename to `infodash-YYYYMMDDTHHMMSSZ.sqlite3`; then record success. On failure, remove only the resolved temporary file and record a safe code.

- [ ] **Step 4: Implement rotation and scheduled handler**

Sort successful backups by completion descending, retain exactly configured `keep`, and delete only paths that resolve inside the configured backup directory and match the InfoDash filename pattern. Default interval is 86,400 seconds and default keep is seven.

Run: `bundle exec standardrb && bundle exec rspec spec/integration/backups`

Expected: consistency, validation, path safety, and rotation examples pass.

- [ ] **Step 5: Commit backup creation**

```bash
git add db/migrate/040_create_backup_records.rb lib/infodash/backups lib/infodash/repositories/backup_repository.rb lib/infodash/jobs/handlers/create_backup.rb spec/integration/backups
git commit -m "feat: create rotating SQLite backups"
```

### Task 2: Safe Restore and Explicit Purge Commands

**Files:**
- Create: `lib/infodash/backups/restore.rb`
- Create: `lib/infodash/admin/purge_source.rb`
- Create: `spec/integration/backups/restore_spec.rb`
- Create: `spec/integration/admin/purge_source_spec.rb`
- Modify: `bin/infodash`

**Interfaces:**
- Consumes: exact backup/database/source targets and a stopped-server lock.
- Produces: `restore --from PATH` and `purge source SOURCE_ID --confirm SOURCE_ID` CLI commands.

- [ ] **Step 1: Specify refusal conditions**

Restore refuses when the application lock is held, source equals destination, backup is outside an explicitly supplied path, integrity/schema validation fails, or destination directory is not writable. Purge refuses absent exact confirmation, unknown IDs, or an active source still present in YAML.

- [ ] **Step 2: Implement process lock shared with server**

Server acquires an exclusive nonblocking lock on `<database_path>.lock` for its lifetime. Restore and purge acquire the same lock before mutation. Failure prints `InfoDash is running; stop it before this operation` and exits `75`.

- [ ] **Step 3: Implement recoverable restore**

Validate first, rename an existing destination to a timestamped `.pre-restore` sibling, copy the backup to a temporary sibling with mode `0600`, fsync, atomically rename into place, open it, and run validation again. If post-copy validation fails, restore the `.pre-restore` database. Never delete the pre-restore copy automatically.

- [ ] **Step 4: Implement source purge transaction**

Resolve the source type, delete source-family records through its registered repository, delete attempts/jobs/runtime state/core links/source row in one database transaction, then remove the cached snapshot. Print row counts by table. The CLI never accepts globs or multiple IDs.

Run: `bundle exec rspec spec/integration/backups/restore_spec.rb spec/integration/admin/purge_source_spec.rb`

Expected: refusal, rollback, and exact-target examples pass.

- [ ] **Step 5: Commit administrative commands**

```bash
git add lib/infodash/backups/restore.rb lib/infodash/admin bin/infodash spec/integration/backups/restore_spec.rb spec/integration/admin
git commit -m "feat: add safe restore and purge"
```

### Task 3: Structured Logging, Correlation, and Final Health

**Files:**
- Create: `lib/infodash/logging/logger.rb`
- Create: `lib/infodash/logging/correlation.rb`
- Create: `spec/unit/logging/logger_spec.rb`
- Create: `spec/requests/correlation_spec.rb`
- Modify: `lib/infodash/diagnostics/redactor.rb`
- Modify: `lib/infodash/api.rb`
- Modify: `lib/infodash/api/routes/health.rb`
- Modify: `lib/infodash/boot.rb`

**Interfaces:**
- Consumes: environment, output IO, redactor, runtime component probes.
- Produces: request/job/source correlation and production JSON log events.

- [ ] **Step 1: Specify log shape and redaction**

Production events contain timestamp, level, event, correlation ID, optional job/source IDs, duration, and safe structured fields. Development events render one readable line. Tests recursively search serialized output and exceptions for configured token values and fixture secrets.

- [ ] **Step 2: Implement one logging facade**

```ruby
def emit(level, event, fields = {})
  record = {timestamp: @clock.now.iso8601(6), level:, event:}.merge(@context.call).merge(fields)
  safe = @redactor.call(record)
  @io.puts(@environment == "production" ? JSON.generate(safe) : format_text(safe))
end
```

All application modules receive this facade rather than global `Logger` access.

- [ ] **Step 3: Propagate correlation IDs**

Accept a valid incoming `X-Request-ID` matching 1–128 safe characters or generate a UUID. Return it in every response. Job enqueue records a correlation ID; worker execution restores it and adds job/source context without thread-local leakage between jobs.

- [ ] **Step 4: Complete readiness and diagnostics**

Required readiness components: configuration activated, database writable, scheduler tick recent, expected workers alive, cache warm with no missing enabled source. Backup and Ollama states are optional/degraded. Admin health includes latest backup result; reader source health remains sanitized.

Run: `bundle exec standardrb && bundle exec rspec spec/unit/logging spec/requests`

Expected: JSON/text formats, propagation, no leakage, and readiness semantics pass.

- [ ] **Step 5: Commit production observability**

```bash
git add lib/infodash/logging lib/infodash/diagnostics/redactor.rb lib/infodash/api lib/infodash/boot.rb spec/unit/logging spec/requests
git commit -m "feat: add structured correlated logs"
```

### Task 4: Native macOS and systemd Operation

**Files:**
- Create: `deploy/systemd/infodash.service`
- Create: `deploy/systemd/infodash.env.example`
- Create: `config/puma.rb`
- Create: `bin/setup`
- Create: `docs/operations/development.md`
- Create: `docs/operations/install-raspberry-pi.md`
- Create: `docs/operations/configuration.md`
- Create: `docs/operations/backup-and-restore.md`
- Create: `docs/operations/troubleshooting.md`
- Create: `spec/fixtures/systemd/expected-security.txt`
- Create: `spec/operations/deployment_spec.rb`

**Interfaces:**
- Consumes: existing executable/config contract.
- Produces: one-command local start and a hardened native systemd deployment.

- [ ] **Step 1: Specify deployment-file invariants**

Test the unit runs one Puma process, uses explicit user/group/working directory/config paths, restarts on failure, waits 30 seconds for stop, sets `UMask=0077`, enables `NoNewPrivileges`, protects system/home, grants writes only to data/backup paths, starts after network-online, and never embeds secrets.

- [ ] **Step 2: Configure single-process Puma**

`config/puma.rb` uses zero cluster workers, request threads `min 0, max 8`, bind/port from validated boot configuration, no daemonization, and `preload_app!` disabled. The application worker pool remains exactly three by default and is unrelated to Puma request threads.

- [ ] **Step 3: Implement local setup and run docs**

`bin/setup` verifies Ruby 4.0.6, installs the bundle, copies example configuration only when targets are absent, validates config, migrates a development database, and prints `bundle exec ruby bin/infodash server ...`. It never overwrites local files.

- [ ] **Step 4: Document production lifecycle**

Document OS packages, dedicated user, Ruby installation, directory ownership, config validation, migration, unit installation, start/stop/status/journal commands, upgrade rollback, backup inspection, restore with stopped service, and common diagnostic API calls.

Run: `bundle exec rspec spec/operations/deployment_spec.rb && bundle exec standardrb`

Expected: unit invariants and formatting pass.

- [ ] **Step 5: Commit deployment documentation**

```bash
git add deploy config/puma.rb bin/setup docs/operations spec/fixtures/systemd spec/operations
git commit -m "docs: add native Pi operations"
```

### Task 5: Provider-Neutral AI Seam and Design Records

**Files:**
- Create: `lib/infodash/ai/summary_request.rb`
- Create: `lib/infodash/ai/summary_result.rb`
- Create: `lib/infodash/ai/provider.rb`
- Create: `lib/infodash/ai/unavailable_provider.rb`
- Create: `spec/unit/ai/provider_contract_spec.rb`
- Create: `docs/decisions/004-in-process-jobs-and-cache.md`
- Create: `docs/decisions/005-optional-ollama-boundary.md`

**Interfaces:**
- Consumes: normalized text/item references and provider configuration in a later phase.
- Produces: stable value contracts without network calls or inference.

- [ ] **Step 1: Define the provider contract in tests**

```ruby
request = InfoDash::AI::SummaryRequest.new(
  "summary-1", "feed", ["entry-1"].freeze, "Plain normalized text", "brief", 256
)

expect(successful_provider.summarize(request)).to eq(
  InfoDash::AI::SummaryResult.new("summary-1", "Brief summary", "test-model", 42, {}.freeze)
)

expect { unavailable_provider.summarize(request) }
  .to raise_error(InfoDash::AI::ProviderUnavailable, "local provider disabled")
```

The successful contract double returns the defined result shape: request ID, text, model, token count, and provenance. The actual unavailable provider raises `ProviderUnavailable` with a safe provider name when invoked.

- [ ] **Step 2: Implement immutable values and abstract interface**

Validate nonempty request ID/type/text, bounded maximum output tokens `1..4096`, deeply frozen item IDs/provenance, and a result whose request ID matches. `Provider#summarize` raises `NotImplementedError`; no Ollama gem or HTTP call is added.

- [ ] **Step 3: Add optional health representation**

Define provider health values `disabled`, `healthy`, or `degraded` with safe code and checked time. Default is `disabled`; it does not affect readiness.

- [ ] **Step 4: Record remaining ADRs and verify**

ADR 004 records in-process leased jobs, three-worker default, immutable RAM cache, and rejected separate worker/Redis. ADR 005 records future worker-to-Ollama localhost HTTP calls, fail-soft health, plausible Gemma 3 1B/Qwen3 1.7B candidates, and mandatory later Pi benchmarking.

Run: `bundle exec standardrb && bundle exec rspec spec/unit/ai`

Expected: contract, validation, immutability, and health examples pass without opening sockets.

- [ ] **Step 5: Commit AI seam and ADRs**

```bash
git add lib/infodash/ai spec/unit/ai docs/decisions/004-in-process-jobs-and-cache.md docs/decisions/005-optional-ollama-boundary.md
git commit -m "docs: define optional AI boundary"
```

### Task 6: Acceptance Suite and Release Checklist

**Files:**
- Create: `spec/system/phase_1_acceptance_spec.rb`
- Create: `spec/system/restart_recovery_spec.rb`
- Create: `docs/operations/phase-1-checklist.md`
- Modify: `lib/tasks/benchmark.rake`
- Modify: `Rakefile`
- Create: `README.md`

**Interfaces:**
- Consumes: every implemented Phase 1 component.
- Produces: `rake verify`, acceptance evidence, and a human release checklist.

- [ ] **Step 1: Write complete acceptance scenarios**

The system suite boots a real temporary runtime and fake HTTP server, configures two profiles sharing a feed plus one profile sensor, fetches/updates/not-modifies/fails a feed, ingests/replays/conflicts a sensor batch, checks profile grants, serves RAM snapshots, inspects diagnostics, runs rollup/retention, creates/validates a backup, shuts down with a leased job, restarts, and completes recovery.

- [ ] **Step 2: Add the aggregate verification command**

```ruby
desc "Run every Phase 1 release check"
task verify: %i[lint spec openapi_validate]

task :openapi_validate do
  Rake::Task["openapi:validate"].invoke
end
```

Make `spec` include unit, integration, request, operations, and system directories; keep performance benchmarks separate and non-gating.

- [ ] **Step 3: Run fresh-database and upgrade checks**

Create a database at the end of each prior migration range fixture, migrate to latest, run integrity/foreign-key checks, and boot. Also migrate from empty to latest. Expected schema version is `40` or the actual final migration number if a corrective additive migration was required.

- [ ] **Step 4: Execute all verification and document results**

Run:

```bash
bundle exec rake verify
bundle exec rake benchmark:snapshots DURATION=30
```

Expected: `rake verify` exits zero; benchmark exits zero with no request errors and writes p50/p95/p99/RSS results without enforcing thresholds. Record Pi hardware, OS, Ruby, commit, configuration, and result path in the checklist.

- [ ] **Step 5: Commit acceptance evidence**

```bash
git add spec/system docs/operations/phase-1-checklist.md lib/tasks/benchmark.rake Rakefile README.md
git commit -m "test: verify Phase 1 acceptance"
```

## Plan 6 Completion Check

On macOS, run setup, full verification, manual server start, diagnostics, backup, and stopped restore. On the Pi, validate config, migrate, start through systemd, inspect readiness/journal, run the non-gating benchmark, stop gracefully, and verify restart recovery. Confirm no Ollama process is required and no inference call occurs. Completion of this check finishes Phase 1 server implementation only.
