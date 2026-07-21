# InfoDash Phase 1 Implementation Roadmap

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to execute the linked plans in order. Do not combine plans into one unreviewed implementation pass.

**Goal:** Deliver the approved InfoDash Phase 1 server through six bounded, independently testable implementation plans.

**Architecture:** A Roda and Sequel modular monolith runs one Puma process containing the HTTP API, scheduler, and three worker threads. SQLite in WAL mode is authoritative; bounded immutable per-source snapshots serve eager reads from RAM.

**Tech Stack:** Ruby 4.0.6, Roda 3.105, Sequel 5.106, SQLite3 2.9, Puma 8.0, RSpec 3.13, Rack::Test 2.2, JSONSchemer 2.5, Committee 5.6, Standard 1.55, HTTPX 1.8, RSS 0.3.

## Global Constraints

- Target Raspberry Pi 5 with 8 GB RAM and 64-bit Linux ARM; support direct macOS development.
- Run one application process with three worker threads by default; do not add Redis, PostgreSQL, or a separate worker service.
- Treat SQLite in WAL mode as the system of record and repository objects as the only SQL boundary.
- Keep routes limited to transport, validation, authorization, and application-service calls.
- Keep adapters free of persistence; they return normalized change sets for atomic application.
- Serve warmed multi-source snapshots entirely from bounded in-process memory.
- Store and serialize all timestamps in UTC using RFC 3339.
- Use TDD, deterministic clocks/randomness, hermetic provider fakes, Standard Ruby formatting, and frequent focused commits.
- Keep production secrets out of Git, logs, diagnostics, exceptions, and API responses.
- Do not implement TUI, React, Gmail, Reddit, MQTT, linked-article scraping, or actual AI inference.

---

## Plan Order

1. [Foundation and configuration](2026-07-21-01-foundation-and-configuration.md) establishes the executable, config validation, SQLite core schema, profiles, shared sources, token grants, liveness, readiness, and OpenAPI baseline.
2. [Durable jobs and diagnostics](2026-07-21-02-durable-jobs-and-diagnostics.md) adds leased jobs, scheduling, worker lifecycle, fetch-attempt persistence, redaction, backoff, and diagnostic APIs.
3. [Snapshot cache and batch API](2026-07-21-03-snapshot-cache-and-batch-api.md) adds immutable bounded snapshots, cache warm-up/repair, profile-scoped multi-source reads, and ETags.
4. [RSS and Atom feeds](2026-07-21-04-rss-and-atom-feeds.md) implements the first pull family end to end.
5. [Sensor ingest, retention, and rollups](2026-07-21-05-sensor-ingest-retention-and-rollups.md) implements the push family, idempotency, history, expiration, and numeric aggregates.
6. [Backups and production operations](2026-07-21-06-backups-and-production-operations.md) adds online backups, safe restore/purge commands, systemd deployment, structured logs, ADRs, Ollama seams, end-to-end checks, and benchmark reporting.

Each plan ends in working software and a green full suite. Stop after each plan for review even when executing automatically; the review checks are technical gates, not requests for product approval.

## Locked File Map

```text
Gemfile                         Runtime and development dependencies
.ruby-version                   Pinned Ruby runtime
Rakefile                        Test, lint, database, and contract tasks
config.ru                       Rack entry point
bin/infodash                    Server and administrative CLI
config/schema.json              Operator configuration schema
config/examples/*.yml           Safe example configuration
openapi/openapi.yml             Normative /v1 API contract
db/migrate/*.rb                 Ordered Sequel migrations
lib/infodash.rb                 Namespace and loader
lib/infodash/boot.rb            Composition root
lib/infodash/api.rb             Root Roda application
lib/infodash/api/routes/*.rb    Narrow route modules by capability
lib/infodash/config/*.rb        Load, validate, and reconcile YAML
lib/infodash/database.rb        Connection and migration policy
lib/infodash/auth/*.rb          Token verification and authorization
lib/infodash/jobs/*.rb          Durable queue, scheduler, workers, handlers
lib/infodash/diagnostics/*.rb   Redaction and operational reads
lib/infodash/snapshots/*.rb     Snapshot value, registry, cache, and service
lib/infodash/sources/feeds/*.rb Feed adapter, repository, service, and views
lib/infodash/sources/sensors/*.rb Sensor ingest, repository, views, retention
lib/infodash/backups/*.rb       Online backup, rotation, validation, restore
lib/infodash/ai/*.rb            Provider-neutral summary contracts
spec/unit/**/*_spec.rb          Policy and value-object tests
spec/integration/**/*_spec.rb   SQLite and multi-component tests
spec/requests/**/*_spec.rb      Rack/OpenAPI request tests
spec/support/*.rb               Database, config, clock, and HTTP fakes
docs/decisions/*.md             Numbered ADRs
docs/operations/*.md            Install, run, backup, restore, troubleshoot
```

No file should combine route parsing, domain decisions, SQL, and provider I/O. Split a file before it exceeds roughly 250 lines unless keeping it whole materially improves comprehension.

## Cross-Plan Interfaces

These signatures are fixed for neighboring plans. A plan may extend a returned immutable data object with optional fields but must not rename these methods without updating all later plans first.

```ruby
module InfoDash
  AppConfig = Data.define(:environment, :database_path, :bind, :port,
    :worker_count, :profiles, :sources, :profile_sources, :tokens, :backup)

  SourceRef = Data.define(:id, :type, :enabled, :schedule, :settings, :retention)
  Change = Data.define(:operation, :external_id, :attributes)
  ChangeSet = Data.define(:source_id, :observed_at, :changes, :metadata)
  Snapshot = Data.define(:source_id, :version, :as_of, :health, :data, :etag)

  module Sources
    class Registry
      def register(type, pull:, adapter:, repository:, snapshot_builder:, retention: nil); end
      def fetch(type); end
    end
  end

  module Jobs
    Job = Data.define(:id, :kind, :arguments, :available_at, :attempts, :lease_token)

    class Queue
      def enqueue(kind:, arguments:, available_at:, unique_key: nil); end
      def claim(now:, lease_seconds:); end
      def complete(id:, lease_token:); end
      def retry_at(id:, lease_token:, available_at:, error_code:); end
    end
  end

  module Snapshots
    class Cache
      def fetch(source_id); end
      def replace(snapshot); end
      def fetch_many(source_ids); end
      def delete(source_id); end
    end
  end
end
```

## Database Migration Ownership

| Range | Owner |
| --- | --- |
| `001`–`009` | Foundation: profiles, sources, links, token metadata, schema state |
| `010`–`019` | Jobs and diagnostics: jobs, source runtime state, attempts/stages |
| `020`–`029` | Feeds |
| `030`–`039` | Sensors, idempotency, and rollups |
| `040`–`049` | Backups and later operational metadata |

Never edit an applied migration. Add the next migration in the owning range and test both a fresh migration and an upgrade from the previous plan's schema.

## Verification at Every Plan Boundary

Run from the repository root:

```bash
bundle exec standardrb
bundle exec rake db:migrate APP_ENV=test
bundle exec rspec
bundle exec rake openapi:validate
```

Expected result: all commands exit zero; RSpec reports no failures; the OpenAPI document parses and every request contract example validates.

## Design Coverage Matrix

| Approved design requirement | Owning plan/tasks |
| --- | --- |
| Roda/Sequel executable, SQLite WAL, macOS entry point | Plan 1, Tasks 1 and 3 |
| Separate YAML/secrets, validation, restart reconciliation | Plan 1, Tasks 2 and 5 |
| Profiles, shared sources, named tokens, capability/profile grants | Plan 1, Tasks 3–5 |
| Durable leased jobs, interval scheduling, jitter, backoff, worker shutdown | Plan 2, Tasks 1–3 |
| Persistent attempt stages, redaction, reader/admin diagnostics | Plan 2, Tasks 4–5 |
| Immutable bounded snapshots, warm-up, repair, batch reads, ETags | Plan 3, Tasks 1–5 |
| Conditional RSS/Atom fetch, idempotent mutation, history, expiration | Plan 4, Tasks 1–5 |
| Atomic sensor batches, events, replay, snapshots, history | Plan 5, Tasks 1–4 |
| Hour/day rollups and delete-after-rollup retention | Plan 5, Task 5 |
| Online backup, validation, rotation, safe restore, explicit purge | Plan 6, Tasks 1–2 |
| Structured logs, correlation, readiness, systemd, operations docs | Plan 6, Tasks 3–4 |
| Optional fail-soft Ollama seam without inference | Plan 6, Task 5 |
| Full acceptance flow and non-gating Pi benchmark | Plans 3 Task 5 and 6 Task 6 |
| Numbered ADR history | Plans 1, 4, 5, and 6 |

## Documentation and Commit Policy

- Add or supersede an ADR whenever implementation forces a material choice not already settled by the design.
- Update OpenAPI in the same commit as route behavior.
- Update operations documentation in the same commit as a CLI or deployment change.
- Use one Conventional Commit per task, with subject lines under 50 characters where practical.
- Never stage unrelated existing files.

## Completion Boundary

Finishing all six plans satisfies the acceptance criteria in the approved design. It does not authorize client implementation or additional source families. Actual implementation begins only after the user explicitly asks to execute a plan.
