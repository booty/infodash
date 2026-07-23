# InfoDash Code-Rationale Documentation Design

**Date:** 2026-07-22

**Status:** Approved

## Purpose

Make the complete InfoDash foundation approachable to a maintainer who is new to Rack, Roda, Sequel, and Puma. Comments should explain why boundaries and framework constructs exist, record material alternatives that were rejected, and point to primary documentation without turning the code into a line-by-line Ruby tutorial.

This is a documentation-only change. Runtime behavior, public interfaces, dependencies, configuration semantics, database structure, and tests remain unchanged.

## Documentation Style

Use layered rationale:

1. Important files begin with a short description of their responsibility and place in the runtime lifecycle.
2. Non-obvious code receives nearby comments explaining intent, constraints, security implications, or operational consequences.
3. Material architecture choices mention the most relevant discarded alternative briefly. Broader reasoning links to the accepted ADR or Phase 1 design rather than being duplicated.
4. Framework-specific constructs link to primary documentation at their first relevant use. Preferred sources include:
   - [Roda](https://github.com/jeremyevans/roda)
   - [Rack](https://github.com/rack/rack)
   - [Puma](https://github.com/puma/puma)
   - [Sequel](https://sequel.jeremyevans.net/)
   - [JSON Schemer](https://github.com/davishmcclurg/json_schemer)
   - [Committee](https://github.com/interagent/committee)
5. Tests explain the risk, contract, or architectural boundary that each group protects. Comments do not merely paraphrase example descriptions or individual expectations.

Comments should emphasize “why.” They should not narrate obvious assignments, conditionals, or standard Ruby syntax.

## Repository Coverage

Apply the standard retroactively to all hand-maintained foundation artifacts:

- Rack and Roda entry points, routes, request context, and error rendering.
- Boot composition, CLI dispatch, Puma startup, and Rake tasks.
- Configuration loading, schema validation, immutable value objects, reconciliation, examples, and fixtures.
- SQLite connection policy, migration, JSON encoding, and repositories.
- Token verification and authorization policy.
- OpenAPI contract and Committee compatibility tests.
- Unit, request, and integration test support and examples.
- Gem declarations and executable entry points where comments add architectural context.

Use native documentation mechanisms for each format. YAML and OpenAPI may use comments. JSON Schema may use the standard `$comment` keyword. Generated files and formats that should remain machine-owned or singular—including `Gemfile.lock` and `.ruby-version`—remain untouched.

## Architecture-Rationale Placement

Keep rationale nearest the decision it explains:

- Roda's routing tree and JSON plugin are explained in the API class.
- Dependency injection through a configured Roda subclass is contrasted with mutable global state beside `API.build`.
- Rack application construction and lifecycle ownership are explained in `config.ru` and the CLI server path.
- The composition-root decision is explained in `Boot`, with service-location and framework-owned initialization noted as rejected alternatives.
- SQLite WAL, foreign keys, synchronous mode, and connection-pool sizing are explained beside database setup.
- Safe YAML loading and plaintext-token disposal are documented as security boundaries in the loader.
- Transactional desired-state activation and non-destructive source disabling are explained in reconciliation and repositories.
- Timing-safe bearer verification and deliberately indistinguishable authorization failures are explained in authentication code.
- The normative OpenAPI 3.1 document and Committee's 3.0 compatibility view are explained in the contract test.

Use [ADR 001](../../decisions/001-modular-monolith.md) for the full modular-monolith, single-process, and SQLite rationale instead of reproducing it in every component.

## Verification

The documentation pass is complete only when:

- The diff contains documentation and comment changes only.
- `standardrb` reports no offenses.
- The database migration command succeeds.
- The OpenAPI validation command succeeds.
- The complete RSpec suite passes.
- Documentation links are well-formed and point to primary sources where available.
- Comments do not expose credentials, mislabel example tokens as production credentials, or promise unsupported deployment modes.

No new behavior tests are required because behavior is intentionally unchanged. Existing tests serve as regression evidence that the documentation pass did not alter execution.
