# ADR 001: Modular Monolith Foundation

**Status:** Accepted

**Date:** 2026-07-22

## Context

InfoDash Phase 1 needs a small, understandable server that runs directly on macOS during development and as one service on a Raspberry Pi 5 with 8 GB of memory. Its configuration is operator-managed YAML, its API is used only on a trusted LAN in this phase, and later plans add in-process workers, durable jobs, source adapters, snapshots, retention, and backups.

The approved [Phase 1 design](../superpowers/specs/2026-07-21-infodash-phase-1-design.md) prioritizes low operational overhead, explicit component boundaries, and diagnostic APIs.

## Decision

Build InfoDash as a modular Ruby monolith with:

- Roda for the Rack HTTP API.
- Sequel and one SQLite database in WAL mode for persistence.
- One production process, with later background work running in worker threads inside that process.
- YAML as the authoritative desired configuration, validated and reconciled transactionally at boot.
- Repository, policy, route, and configuration boundaries wired through a small composition root.
- A versioned OpenAPI contract for all client-facing endpoints.

The same boot path is used on macOS and Raspberry Pi OS. Production process supervision belongs to `systemd`; it is not embedded in the application.

## Alternatives Considered

- Multiple independently deployed services would isolate components, but add network boundaries, deployment coordination, and memory overhead without a Phase 1 scaling need.
- PostgreSQL plus an external job queue would provide stronger multi-process coordination, but require additional services and administration on the target Pi.
- Multiple API processes would increase request concurrency, but make the planned in-memory snapshot cache and worker ownership distributed concerns.
- A larger full-stack framework would provide more conventions, but add subsystems InfoDash does not currently need and obscure the intentionally narrow boundaries.

## Consequences

The installation has one deployable unit, one database to back up, and deterministic local cache ownership. Transactions can span configuration reconciliation and later source operations without distributed coordination. Development and production remain close.

SQLite write throughput and a single-process failure domain are accepted constraints. Blocking work must stay out of request handlers, worker concurrency must remain bounded, and multiple API processes are unsupported in Phase 1. If future scale or remote-access requirements invalidate these assumptions, that change requires a new ADR rather than an implicit topology change.
