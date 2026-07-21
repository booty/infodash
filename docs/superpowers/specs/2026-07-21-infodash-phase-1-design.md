# InfoDash Phase 1 Design

**Date:** 2026-07-21

**Status:** Draft — awaiting written-spec review

**Vision:** [`docs/concept.md`](../../concept.md)

## 1. Purpose

InfoDash Phase 1 is a personal, resource-conscious Ruby server that collects data from pull and push sources, persists it, and serves performant JSON APIs to future TUI and JavaScript clients. It targets a Raspberry Pi 5 with 8 GB of RAM, runs on a trusted home LAN, and supports fewer than twenty independent installations.

Phase 1 delivers one complete vertical slice rather than every source named in the vision:

- One pull family: RSS and Atom feeds.
- One push family: numeric sensor measurements and structured device events over HTTP.
- Shared infrastructure for configuration, profiles, source sharing, authentication, scheduling, durable jobs, retries, diagnostics, caching, retention, rollups, and backups.
- Stable extension seams for later Gmail, Reddit, MQTT, and AI integrations without implementing them now.

The primary design priorities are low operational overhead, bounded resource use, polite external API behavior, clear module boundaries, and code that favors readability over concision.

## 2. Decisions at a Glance

| Concern | Decision |
| --- | --- |
| Application shape | Modular monolith |
| Web framework | Roda |
| Persistence library | Sequel |
| Database | One SQLite database in WAL mode |
| Production topology | One process managed by `systemd` |
| Background work | Worker threads inside the API process |
| Job durability | SQLite-backed jobs with leases |
| Cache | Per-source immutable snapshots in process memory |
| Configuration | Separate `config.yml` and permission-restricted `secrets.yml` |
| Configuration activation | Validate, then explicitly restart |
| Deployment boundary | Trusted LAN only |
| Authentication | Named bearer tokens with capabilities and profile grants |
| Profile model | Multiple profiles; sources may be shared across profiles |
| API contract | Versioned JSON API described by OpenAPI |
| Retention | Per-source expiration; numeric sensor rollups before deletion |
| Backups | Built-in rotating online SQLite backups |
| AI | Provider seam only; future worker jobs call optional local Ollama |
| Design history | Numbered Markdown ADRs under `docs/decisions/` |

## 3. System Architecture

InfoDash is a modular Ruby monolith built on Roda and Sequel. Production runs as one `systemd`-managed process on 64-bit Linux ARM. The same application entry point runs directly on macOS for development.

The runtime has four areas:

### 3.1 HTTP API

Roda routes authenticate tokens, enforce capability and profile grants, validate requests, and call application services. Routes do not fetch external data or issue database queries directly.

### 3.2 Background Runtime

An in-process scheduler and a small configurable thread pool claim durable SQLite jobs. Jobs perform source fetches, retries, retention, sensor rollups, backups, cache repair, and—after Phase 1—AI summaries. Per-source locks prevent overlapping work for the same source.

### 3.3 Domain Modules

Shared modules own profiles, sources, source links, authentication, schedules, jobs, attempts, backups, and runtime health. Source-family modules own their typed records, normalization, change-set validation, persistence operations, retention policy, snapshot construction, and source-specific API serialization.

Phase 1 registers source-family implementations explicitly at boot. It does not provide dynamic plugin discovery or a third-party plugin API.

### 3.4 Persistence and Read Cache

One SQLite database in WAL mode is the system of record. Repository objects are the only components allowed to issue SQL. After a successful source transaction, the affected source's immutable in-memory snapshot is rebuilt and atomically replaced.

The single-process topology is intentional. It reduces Pi memory use, keeps cache invalidation local and deterministic, and avoids an external queue or cache service. Multiple API processes are unsupported in Phase 1.

## 4. Component Boundaries

Each component has one clear responsibility and communicates through explicit interfaces.

| Component | Responsibility | Depends on |
| --- | --- | --- |
| HTTP routes | Transport, request validation, response formatting | Auth policy, application services |
| Auth policy | Token verification and capability/profile authorization | Repositories, loaded secret hashes |
| Application services | Coordinate use cases and transactions | Repositories, cache, job service |
| Scheduler | Determine which recurring work becomes eligible | Source runtime state, job service |
| Worker pool | Claim and execute durable work | Job repository, job handlers |
| Source adapter | External I/O and provider-specific parsing | HTTP client, source configuration |
| Change-set service | Validate and atomically apply normalized changes | Source-family repository |
| Source-family repository | Typed persistence and queries | Sequel/SQLite |
| Snapshot builder | Build a bounded immutable current view | Source-family repository |
| Snapshot cache | Serve and atomically replace per-source views | Memory only after warm-up |
| Retention service | Expire data and build numeric rollups | Source-family repository |
| Backup service | Create, validate, rotate, and report backups | SQLite online backup API |
| Diagnostics service | Expose safe runtime and attempt history | Operational repositories, redactor |

A source adapter performs external I/O and returns a normalized change set. It cannot write to SQLite. The relevant source-family service validates the complete set and applies it in one transaction. This separates provider quirks from persistence and makes fetch retries deterministic.

The normalized change-set vocabulary supports upsert, delete or tombstone, and complete-snapshot reconciliation. Phase 1 feeds primarily use upserts. The broader vocabulary is included because mutable list sources such as Gmail and Reddit require it, and it does not require speculative provider infrastructure.

## 5. Data Model

### 5.1 Shared Operational Data

The schema includes these conceptual records; exact table and column names may be refined in the implementation plan without changing their semantics:

- Profiles.
- Sources.
- Many-to-many links between profiles and sources.
- API token hashes, capabilities, and token-to-profile grants.
- Durable jobs, availability times, attempt counts, and leases.
- Fetch attempts and structured attempt stages.
- Per-source runtime state, scheduling state, failure counts, and backoff state.
- Idempotency keys and prior ingest outcomes.
- Backup results and rotation metadata.

### 5.2 Source Ownership and Sharing

Sources exist at installation scope and may be linked to multiple profiles. A shared source is fetched once, stored once, and cached once. Each profile link controls whether the source is visible through that profile. A token may be granted access to one or more profiles.

Phase 1 does not support profile-specific transformations of a shared source. If two profiles require different source configuration, filters, credentials, or retention, the operator defines two distinct sources.

### 5.3 External Identity and Mutation

Records use stable source-scoped external IDs. When a known external item changes, InfoDash updates current state and preserves `first_seen_at`, `last_seen_at`, and `updated_at`. It does not preserve every historical revision.

Feed identifiers prefer a stable entry ID or GUID supplied by the feed. The adapter uses a documented deterministic fallback when none exists. A fallback collision is recorded as a validation failure rather than silently merging conflicting entries.

### 5.4 Time and Values

All persisted timestamps are UTC. APIs serialize timestamps as RFC 3339 strings with an explicit UTC offset.

Sensor input has two record categories:

- **Numeric measurements:** device, metric, numeric value, optional unit, timestamp, and tags.
- **Structured events:** device, event type, JSON payload, timestamp, and tags.

Only numeric measurements are aggregated. Structured JSON event payloads have configured size and nesting limits and are never interpreted as time-series values.

## 6. Configuration

YAML is the source of truth for operator-managed configuration.

### 6.1 Files

- `config.yml` contains profiles, sources, profile links, schedules, retention, rollup policies, cache limits, worker settings, backup policy, and named references to secrets.
- `secrets.yml` contains bearer tokens and provider credentials. Production startup requires restrictive ownership and file permissions.

The repository contains example files without real secrets. The production files live outside the application checkout.

### 6.2 Validation and Activation

A preflight command parses both files, validates their schemas, resolves references, rejects duplicate stable IDs, verifies secret availability and permissions, and reports all discoverable errors together. It performs no mutation.

Configuration takes effect only after an explicit process restart. On startup, InfoDash validates again and reconciles the desired YAML state with database metadata in one controlled activation step.

Removing a source disables future scheduling but does not delete collected data. Removing a profile link hides the source from that profile. Existing data remains subject to its last active retention policy. Permanent deletion requires an explicit administrative purge command with an exact target.

## 7. Authentication and Authorization

Phase 1 is reachable only on a trusted LAN, but every non-liveness API uses bearer-token authentication.

Named tokens have one or more capabilities:

- `read`: read profile data and sanitized diagnostics.
- `ingest`: submit data to explicitly granted push sources.
- `admin`: inspect installation-wide operations and invoke administrative actions.

Each token also has an allowed-profile list. Source access requires both an appropriate capability and a link between the requested profile and source. Administrative access does not imply that secrets or raw private provider payloads may be returned.

Plaintext tokens live only in `secrets.yml` and client configuration. InfoDash stores secure token hashes in runtime metadata and compares credentials using timing-safe behavior. Logs and diagnostic records redact authorization headers, tokens, declared secret fields, sensitive URL parameters, and private payloads.

TLS termination, passwords, sessions, account recovery, and public-internet threat hardening are deferred. Future remote access should be introduced through a VPN or authenticated reverse proxy before exposing the application itself.

## 8. API Design

All application endpoints live under `/v1` and use JSON. A versioned OpenAPI document is the normative client contract and includes schemas, examples, pagination, authentication requirements, and a consistent error envelope. Representative responses are validated against the specification in tests.

### 8.1 Snapshot Read Path

The primary eager-client endpoint is profile-scoped and accepts a bounded list of source IDs. Its flow is:

1. Authenticate the token.
2. Verify `read`, profile access, and each source link.
3. Read the current immutable snapshot for each source from RAM.
4. Return one response containing the source data and per-source metadata.

Each source includes its own `as_of`, cache version, and health. The response is not a globally consistent historical cut. The endpoint never waits for a refresh and never performs external I/O or a SQLite query after cache warm-up.

Snapshot responses support `ETag` and conditional requests. A client polling unchanged data may receive `304 Not Modified` without JSON serialization of the full body.

### 8.2 Detailed Reads

Resource endpoints provide paginated feed history, sensor history, numeric rollups, and structured events. These endpoints may query indexed SQLite tables and are not intended for high-frequency polling.

### 8.3 Sensor Ingest

Push clients submit authenticated batches with a required stable idempotency key. The entire batch is parsed and validated before any write. A successful batch commits atomically, records the response associated with its idempotency key, and refreshes the source snapshot. Replaying the same key with the same payload returns the prior outcome without reinsertion. Reusing a key with a different payload is a conflict.

### 8.4 Diagnostics

Diagnostics are API features, not log-only troubleshooting aids.

Profile readers may inspect sanitized status and history for linked sources:

- Last successful refresh and last attempted refresh.
- Next scheduled run.
- Cache age and snapshot version.
- Consecutive failures and current backoff.
- Paginated fetch-attempt summaries.
- Sanitized error code, message, stage, HTTP status when applicable, duration, bytes received, and items processed.

Administrators may additionally inspect detailed worker, scheduler, database, cache, backup, and structured attempt-stage information. Neither access level returns secrets, authorization headers, sensitive query parameters, or raw private payloads.

Operational APIs also include a detail-free unauthenticated liveness endpoint and authenticated readiness/component-health endpoints.

## 9. Snapshot Cache

The cache is a bounded in-process map from source ID to an immutable source-family snapshot. Shared sources have one snapshot regardless of how many profiles link to them. Profile authorization and source-link filtering happen before snapshots are combined.

On startup, InfoDash warms every enabled source snapshot from SQLite before reporting ready. A successful source transaction rebuilds and atomically swaps only the affected snapshot. Readers see either the complete old snapshot or the complete new snapshot, never a partially mutated object.

Snapshot builders enforce configurable item and byte bounds. The cache contains current dashboard views, not complete history. Detailed history remains in SQLite.

If persistence commits but snapshot replacement fails, the attempt records a distinct cache-refresh failure and schedules a durable rebuild job. The prior snapshot remains available and is marked stale in diagnostics. Cache failure never rolls back already committed source data.

Redis, Solid Cache, and cross-process invalidation are unnecessary and unsupported in the Phase 1 single-process topology.

## 10. Scheduling and Durable Jobs

Recurring pull schedules are configured as intervals such as `15m` or `2h`. The next normal run is calculated from completion of the last successful attempt. Small random jitter prevents synchronized requests across sources and installations.

Jobs are SQLite records containing type, arguments or stable references, state, availability time, attempt count, and an expiring lease. Worker threads claim jobs transactionally. The pool defaults to three worker threads and remains configurable for different hardware or workloads.

Only one active job per source is allowed. Optional per-host concurrency limits prevent several configured sources from overwhelming the same remote service.

When shutting down, the process stops claiming work and gives active handlers a bounded grace period. If the process exits mid-job, its lease expires and the job becomes claimable again. Every handler must therefore be idempotent or use an idempotency boundary around its side effects.

Maintenance jobs perform retention, numeric rollups, operational-history pruning, backups, and cache repair. Future AI summaries use the same durable job mechanism.

## 11. External Fetch Behavior

Pull adapters use a shared HTTP client policy:

- Identifiable user agent.
- Connection and request timeouts.
- Response-size limits.
- Redirect limits and safe redirect handling.
- Conditional requests using `ETag` and `Last-Modified` when providers support them.
- No automatic fetch caused by a client read.

Every attempt is recorded whether it succeeds, returns not-modified, or fails. The record contains safe structured metadata sufficient to explain why a source is stale.

Failure classes determine scheduling:

- Network failures, timeouts, `429`, and retryable `5xx` responses receive capped exponential backoff with jitter.
- A valid provider `Retry-After` takes precedence over the calculated delay.
- Authentication failures, invalid URLs, unsupported formats, and other configuration failures stop rapid retry and mark the source as requiring attention.
- Parse or validation failures reject the complete change set and preserve the prior database state and snapshot.
- Internal persistence and snapshot failures are classified separately from provider failures.

Backoff state is persisted across restarts. A later successful attempt clears consecutive-failure state and resumes the normal interval.

## 12. Phase 1 Source Families

### 12.1 RSS and Atom Feeds

The feed adapter supports RSS and Atom URLs. It stores feed-provided metadata and content but does not fetch linked article pages. It performs idempotent upserts and updates current entries when feed-provided fields change.

The cached feed view exposes health and the newest configurable number of entries. Older entries are available through indexed paginated history endpoints. Feed data uses configurable expiration; Phase 1 does not aggregate feed entries.

### 12.2 Sensors and Device Events

The sensor API accepts numeric measurements and structured events in atomic idempotent batches. Numeric series may be rolled into hourly and daily aggregates containing count, minimum, maximum, sum, and average. Rollup work completes before eligible raw samples are deleted.

Raw retention, enabled rollup levels, and aggregate retention are configurable per source. Structured events use expiration only.

MQTT is out of scope. Devices unable to make authenticated HTTP requests require a local gateway program that translates their protocol into the InfoDash ingest contract.

## 13. Retention and Backups

Every source has an explicit retention policy. Maintenance jobs delete expired feed entries, structured events, operational histories, and sensor data. Numeric raw samples are not deleted until all configured rollups covering them have completed successfully.

InfoDash creates consistent database backups using SQLite's online backup mechanism while the service is running. It validates each completed backup, records its path, size, timing, and outcome, and rotates local copies according to configuration.

Copying backups off-device remains the operator's responsibility. Restore is a documented explicit command that validates the candidate backup and refuses to overwrite a running database. Configuration and secrets are outside the SQLite backup and must be included in the operator's separate host backup policy.

## 14. AI Extension Boundary

Phase 1 defines provider-neutral summary job inputs, outputs, provenance, and result storage interfaces but performs no inference.

The intended first local provider is Ollama running as a separate localhost service. An InfoDash worker thread claims a durable summary job, calls Ollama's HTTP API with strict timeouts and bounded output, validates the result, stores it, and refreshes the relevant snapshot. Ollama owns model loading and inference memory; its absence or failure does not take down InfoDash or stop source collection.

AI is optional and fail-soft. Repeated provider failures use capped retries and appear as degraded diagnostics. They do not fail core readiness.

Gemma 3 1B and Qwen3 1.7B are plausible small-model candidates for a Raspberry Pi 5 with 8 GB RAM. Their usefulness is a hypothesis, not a Phase 1 guarantee. A later phase must benchmark representative feed, Reddit, and email summaries for quality, latency, memory, and thermal behavior before choosing a model.

## 15. Operations and Development

### 15.1 Production

Production uses a pinned supported Ruby version and Bundler lockfile on 64-bit Linux ARM. A `systemd` unit runs the application, restarts it after unexpected failure, sends structured JSON logs to the journal, and grants a bounded graceful-shutdown interval.

Application code, configuration, secrets, SQLite data, and backups reside in separate documented directories with least-privilege ownership and permissions.

### 15.2 Local Development

One command starts the HTTP server, scheduler, and worker threads on macOS using the same process entry point as production. Development uses a local configuration/data directory, readable logs, fast restart, and deterministic fake-source support. Ollama and live external providers are not required for normal development or tests.

### 15.3 Logging and Health

Production logs are structured JSON; development logs are human-readable. Requests, jobs, attempts, and sources carry correlation IDs. Central redaction runs before any log or diagnostic persistence.

Startup fails safely on invalid configuration, inaccessible secrets, incompatible database schema, database unavailability, or inability to warm the core snapshot cache. Optional systems such as Ollama report degraded health without preventing startup.

## 16. Testing Strategy

The normal automated suite is hermetic:

- Unit tests cover scheduling, backoff, authorization, redaction, change-set validation, retention, rollups, and snapshot construction.
- Repository tests use real temporary SQLite databases with migrations and WAL behavior enabled.
- Rack request tests cover auth, grants, pagination, error envelopes, diagnostics, ingest idempotency, conditional requests, and OpenAPI conformance.
- Component tests exercise complete fetch-to-database-to-cache flows with deterministic fake HTTP services.
- Concurrency and recovery tests cover job claiming, lease expiry, per-source exclusion, shutdown, interrupted-job replay, atomic snapshot replacement, and cache repair after divergence.
- Operational tests cover configuration validation and reconciliation, online backup, rotation, validation, and restore refusal while running.

Normal tests never call live providers. Optional manual smoke tests may check real feeds and Ollama separately.

Performance tests record an aspirational Raspberry Pi 5 benchmark of 100 sources, 20 clients polling once per second, warmed-cache p95 below 50 ms, and InfoDash process RSS below 1 GB. These numbers guide profiling and regression awareness but are not Phase 1 release gates.

## 17. Phase 1 Acceptance Criteria

Phase 1 is complete when all of the following work end to end:

1. A configured RSS or Atom source fetches politely and idempotently, preserves prior data on failed refresh, and serves a cached current view plus paginated history.
2. Authenticated devices ingest atomic idempotent batches of numeric measurements and structured events.
3. Numeric retention and hourly or daily rollups run automatically without deleting unaggregated raw samples.
4. Multiple profiles link private or shared sources, and named tokens enforce capability and profile grants.
5. The multi-source snapshot endpoint serves warmed requests entirely from RAM with per-source freshness and health metadata.
6. Durable schedules, leases, retry/backoff, attempt histories, and restart recovery function correctly.
7. Profile readers can diagnose stale linked sources through sanitized status and attempt APIs; administrators can inspect deeper operational details.
8. Online SQLite backups validate and rotate automatically, and the documented restore command is safe.
9. OpenAPI describes the implemented `/v1` contract and tests detect representative schema drift.
10. Native startup works manually on macOS and through `systemd` on Linux ARM64.
11. Key implementation decisions are recorded as numbered ADRs under `docs/decisions/`.

## 18. Non-Goals

Phase 1 does not include:

- TUI, React, or administrative HTML clients.
- Public-internet exposure, TLS termination, passwords, sessions, or account recovery.
- Gmail, Reddit, weather, sports, MQTT, or linked-article scraping.
- Production AI summaries or a guaranteed local model.
- Dynamic third-party plugins.
- Redis, PostgreSQL, an external job queue, or a separate worker process.
- High availability or multiple API processes.
- Automatic off-device backup transfer.
- Hot configuration reload.
- Full historical revisions for every mutation.
- Strict performance release gates.

## 19. Alternatives Considered

### 19.1 Rails API-only

Rails provides strong integrated conventions, but its framework and runtime footprint are unnecessary for the selected Pi-oriented vertical slice. Roda and explicit modules retain control over dependencies and process memory.

### 19.2 Sinatra or Bespoke Rack

Both can remain small, but Roda offers a minimal routing core and plugin system without requiring InfoDash to invent as much HTTP structure. A bespoke Rack application would own infrastructure with little compensating benefit.

### 19.3 Plugin-Oriented Microkernel

A formal plugin platform could isolate source packages, but Phase 1 lacks enough diverse implemented sources to know the stable plugin contract. Explicit module registration preserves later extraction without prematurely freezing interfaces.

### 19.4 Event Log and Projections

An immutable event log would improve audit and replay, but it adds projection lifecycle, schema evolution, and storage cost. Current-state typed tables with attempt history meet Phase 1 requirements more directly.

### 19.5 Separate Worker Process

A separate worker improves fault isolation, but duplicates Ruby runtime memory and requires cross-process cache invalidation. Durable leased jobs inside the single process still recover after restarts and better match the Pi deployment goal.

### 19.6 External Cache or Queue

Redis or another service is useful for multi-process deployments. Phase 1 has one process, so SQLite jobs and immutable in-memory snapshots provide the needed behavior with less operational burden.

## 20. References

- [Roda documentation](https://roda.jeremyevans.net/documentation.html)
- [Rails API-only guide](https://guides.rubyonrails.org/v8.0.0/api_app.html)
- [Sinatra documentation](https://sinatrarb.com/intro.html)
- [Hanami guide](https://guides.hanamirb.org/v2.2/introduction/getting-started/)
- [Ollama Linux ARM64 installation](https://docs.ollama.com/linux)
- [Ollama API introduction](https://docs.ollama.com/api/introduction)
- [Gemma 3 model card](https://ai.google.dev/gemma/docs/core/model_card_3)
- [Qwen3 1.7B model card](https://huggingface.co/Qwen/Qwen3-1.7B)
- [llama.cpp](https://github.com/ggml-org/llama.cpp)
