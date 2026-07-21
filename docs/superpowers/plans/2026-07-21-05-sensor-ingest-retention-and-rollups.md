# InfoDash Sensor Ingest, Retention, and Rollups Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Add authenticated, atomic, idempotent sensor batches containing numeric measurements and structured events, plus history, snapshots, expiration, and hourly/daily rollups.

**Architecture:** The ingest route validates bounded JSON into typed batch values and delegates one database transaction to the sensor service. Idempotency stores a request fingerprint and prior response. Maintenance jobs aggregate complete UTC buckets before deleting raw numeric samples.

**Tech Stack:** Existing stack; `BigDecimal` for validation, SQLite numeric aggregates, canonical JSON, and SHA-256 request fingerprints.

## Global Constraints

- Require an `ingest` capability, profile grant, and source link.
- Reject the entire batch if any record is invalid.
- Require an idempotency key; identical replay returns the prior outcome and conflicting reuse returns `409`.
- Roll up numeric measurements only; expire structured events without aggregation.
- Never delete raw measurements until every configured rollup covering them is complete.

---

### Task 1: Sensor Schema and Typed Batch Validation

**Files:**
- Create: `db/migrate/030_create_sensor_data.rb`
- Create: `lib/infodash/sources/sensors/batch.rb`
- Create: `lib/infodash/sources/sensors/validator.rb`
- Create: `spec/unit/sources/sensors/validator_spec.rb`
- Create: `spec/integration/sources/sensors/schema_spec.rb`

**Interfaces:**
- Consumes: parsed JSON and source settings.
- Produces: `Batch`, `Measurement`, and `Event` immutable values plus canonical request fingerprint.

- [ ] **Step 1: Specify exact input limits**

```ruby
it "returns all record errors without producing a batch" do
  result = validator.call({
    "idempotency_key" => "batch-01",
    "measurements" => [{"device" => "bad space", "metric" => "temp", "value" => "hot"}],
    "events" => [{"device" => "sensor-a", "type" => "lan-observation", "payload" => {"x" => [1] * 101}}]
  })

  expect(result.errors.map(&:path)).to include(
    "/measurements/0/device", "/measurements/0/value", "/events/0/payload"
  )
  expect(result.batch).to be_nil
end
```

Enforce 1–1,000 total records, 128-byte idempotency key, stable IDs up to 63 characters, finite numeric values, unit up to 32 characters, timestamps no more than five minutes in the future, at most 20 scalar tags, event payload at most 16 KiB serialized, depth at most 8, and arrays at most 100 elements.

- [ ] **Step 2: Create migration `030`**

Create devices, metric definitions, numeric measurements, structured events, idempotency records, and rollup-progress tables. Measurements index `(source_id, metric_id, observed_at, id)`; events index `(source_id, event_type, observed_at, id)`. Idempotency has unique `(source_id, key)`, fingerprint, response JSON, status, and expiry.

- [ ] **Step 3: Implement immutable batch values**

```ruby
Measurement = Data.define(:device_id, :metric, :value, :unit, :observed_at, :tags)
Event = Data.define(:device_id, :type, :payload, :observed_at, :tags)
Batch = Data.define(:idempotency_key, :fingerprint, :measurements, :events)
ValidationResult = Data.define(:batch, :errors)
```

Normalize numeric input through `BigDecimal(value.to_s)` and convert to Float only after rejecting NaN/infinity and values outside SQLite double range. Compute fingerprint from canonical JSON excluding presentation whitespace but including the idempotency key.

- [ ] **Step 4: Verify validation and migration**

Run: `bundle exec rake db:migrate APP_ENV=test && bundle exec rspec spec/unit/sources/sensors/validator_spec.rb spec/integration/sources/sensors/schema_spec.rb`

Expected: every boundary and aggregated error example passes.

- [ ] **Step 5: Commit sensor schema and validation**

```bash
git add db/migrate/030_create_sensor_data.rb lib/infodash/sources/sensors spec/unit/sources/sensors spec/integration/sources/sensors
git commit -m "feat: validate sensor batches"
```

### Task 2: Atomic Idempotent Ingest Service

**Files:**
- Create: `lib/infodash/sources/sensors/repository.rb`
- Create: `lib/infodash/sources/sensors/ingest_service.rb`
- Create: `spec/integration/sources/sensors/ingest_service_spec.rb`

**Interfaces:**
- Consumes: validated `Batch`, source, repository, snapshot service, clock.
- Produces: `IngestResult = Data.define(:status, :measurement_count, :event_count, :replayed, :accepted_at)`.

- [ ] **Step 1: Specify replay and rollback semantics**

```ruby
it "returns the stored response for identical replay" do
  first = service.call(source:, batch:)
  second = service.call(source:, batch:)

  expect(second.to_h).to eq(first.with(replayed: true).to_h)
  expect(repository.measurement_count).to eq(batch.measurements.length)
end

it "rejects a reused key with another fingerprint" do
  service.call(source:, batch:)
  expect { service.call(source:, batch: changed_batch) }
    .to raise_error(InfoDash::Sources::Sensors::IdempotencyConflict)
end
```

- [ ] **Step 2: Implement one immediate transaction**

```ruby
def persist(source:, batch:)
  @db.transaction(mode: :immediate) do
    existing = find_idempotency(source.id, batch.idempotency_key)
    return replay(existing, batch.fingerprint) if existing

    upsert_devices_and_metrics(source.id, batch)
    insert_measurements(source.id, batch.measurements)
    insert_events(source.id, batch.events)
    result = IngestResult.new(202, batch.measurements.length, batch.events.length, false, @clock.now)
    insert_idempotency(source.id, batch, result)
    result
  end
end
```

Any constraint failure rolls back data and idempotency together. Store the exact canonical response so replay remains stable across process restarts.

- [ ] **Step 3: Refresh only after commit**

`IngestService#call` invokes repository persistence, then refreshes the snapshot. If refresh fails, return the accepted persisted result and let the snapshot service queue repair; do not ask the device to resend an already committed batch.

- [ ] **Step 4: Verify concurrency**

Race two threads with the same key/payload and prove one insert plus equivalent responses. Race same key/different payload and prove one accepted result plus one conflict.

Run: `bundle exec rspec spec/integration/sources/sensors/ingest_service_spec.rb`

Expected: atomicity, restart replay, and races pass.

- [ ] **Step 5: Commit ingest persistence**

```bash
git add lib/infodash/sources/sensors/repository.rb lib/infodash/sources/sensors/ingest_service.rb spec/integration/sources/sensors/ingest_service_spec.rb
git commit -m "feat: ingest idempotent sensor data"
```

### Task 3: Ingest API and Source Registration

**Files:**
- Create: `lib/infodash/api/routes/sensors.rb`
- Create: `spec/requests/sensor_ingest_spec.rb`
- Modify: `lib/infodash/sources/registry.rb`
- Modify: `lib/infodash/api.rb`
- Modify: `openapi/openapi.yml`

**Interfaces:**
- Consumes: validator, ingest service, request context.
- Produces: `POST /v1/profiles/{profile}/sources/{source}/sensor-batches`.

- [ ] **Step 1: Specify authorization and response codes**

Request specs cover `202` first acceptance, `200` replay, `409` fingerprint conflict, `413` body above 1 MiB, `415` non-JSON, `422` aggregated validation, `401/403`, and a source that is linked but not type `sensor`.

- [ ] **Step 2: Implement bounded JSON transport**

Read at most 1 MiB from `rack.input`, require `application/json`, parse one object, authorize `ingest` before validation, and pass only parsed data to the validator. Return counts, `accepted_at`, and `replayed`; do not echo submitted payloads.

- [ ] **Step 3: Register the sensor family**

Register `sensor` with repository, snapshot builder, retention handler, and `pull: false`. Scheduler must never create `fetch_source` jobs for push-only types.

- [ ] **Step 4: Extend OpenAPI and verify**

Run: `bundle exec standardrb && bundle exec rake openapi:validate && bundle exec rspec spec/requests/sensor_ingest_spec.rb`

Expected: all status, auth, and schema cases pass.

- [ ] **Step 5: Commit sensor ingest API**

```bash
git add lib/infodash/api lib/infodash/sources/registry.rb openapi/openapi.yml spec/requests/sensor_ingest_spec.rb
git commit -m "feat: accept sensor batches"
```

### Task 4: Sensor Snapshots and History Reads

**Files:**
- Create: `lib/infodash/sources/sensors/snapshot_builder.rb`
- Create: `lib/infodash/sources/sensors/history_service.rb`
- Create: `lib/infodash/api/routes/sensor_history.rb`
- Create: `spec/unit/sources/sensors/snapshot_builder_spec.rb`
- Create: `spec/requests/sensor_history_spec.rb`
- Modify: `openapi/openapi.yml`

**Interfaces:**
- Consumes: sensor repository, policy, snapshot bounds.
- Produces: sensor snapshot discriminator and measurement/event/rollup history endpoints.

- [ ] **Step 1: Specify current snapshot semantics**

Snapshot data contains `type: "sensor"`, latest measurement per device/metric, newest bounded structured events, and available rollup levels. Preserve units and tags. `as_of` is the latest accepted observation time; an empty sensor source uses source creation time.

- [ ] **Step 2: Implement bounded builder queries**

Use a window query or grouped max plus deterministic ID tie-break to fetch one latest row per series without loading full history. Default events limit is 30 and maximum is 200.

- [ ] **Step 3: Implement history endpoints**

Measurement history requires metric and accepts optional device, start/end, resolution (`raw`, `hour`, `day`), and cursor. Event history requires optional type/device filters. Default limit is 100; maximum 1,000. Sort ascending by `(observed_at, id)` for chart consumption.

- [ ] **Step 4: Extend contracts and verify**

Run: `bundle exec standardrb && bundle exec rake openapi:validate && bundle exec rspec spec/unit/sources/sensors spec/requests/sensor_history_spec.rb`

Expected: ties, units, profile grants, range validation, and all resolutions pass.

- [ ] **Step 5: Commit sensor reads**

```bash
git add lib/infodash/sources/sensors lib/infodash/api/routes/sensor_history.rb openapi/openapi.yml spec/unit/sources/sensors spec/requests/sensor_history_spec.rb
git commit -m "feat: serve sensor views"
```

### Task 5: UTC Rollups and Safe Retention

**Files:**
- Create: `db/migrate/031_create_sensor_rollups.rb`
- Create: `lib/infodash/sources/sensors/rollup_service.rb`
- Create: `lib/infodash/sources/sensors/retention.rb`
- Create: `lib/infodash/jobs/handlers/maintain_source.rb`
- Create: `spec/integration/sources/sensors/rollup_service_spec.rb`
- Create: `spec/integration/sources/sensors/retention_spec.rb`
- Create: `spec/integration/sources/sensors/end_to_end_spec.rb`
- Create: `docs/decisions/003-sensor-rollups.md`

**Interfaces:**
- Consumes: configured raw/hour/day retention, clock, repository, snapshot service.
- Produces: idempotent complete-bucket aggregates and maintenance results.

- [ ] **Step 1: Specify bucket math and deletion safety**

Hourly buckets start at UTC hour boundaries; daily buckets start at UTC midnight. Aggregate count, min, max, sum, and average per source/device/metric/unit/tags fingerprint. Re-running a bucket replaces it deterministically. A raw row is deletable only when every enabled rollup level has a completed bucket covering it.

- [ ] **Step 2: Create migration `031`**

Create `sensor_rollups` with resolution, bucket start/end, grouping identity, aggregates, and unique composite identity. Create `sensor_rollup_runs` with source, resolution, bucket start/end, completion time, and unique bucket key.

- [ ] **Step 3: Implement closed-bucket aggregation**

```ruby
def run(source:, resolution:, now:)
  cutoff = bucket_start(now, resolution)
  pending_buckets(source, resolution, before: cutoff).each do |range|
    @db.transaction do
      @repository.replace_rollups(source.id, resolution, range)
      @repository.mark_rollup_complete(source.id, resolution, range, @clock.now)
    end
  end
end
```

Never aggregate the open current bucket. Use SQLite `COUNT/MIN/MAX/SUM/AVG`; persist sum so future coarser rollups can compute weighted averages.

- [ ] **Step 4: Implement ordered retention and verify end to end**

Maintenance runs hourly rollups, daily rollups, raw deletion, rollup deletion, event deletion, and expired idempotency deletion in that order, then refreshes once if visible data changed. Batch deletes in 1,000-row transactions.

ADR 003 records UTC buckets, grouping identity, aggregate fields, completed-bucket guard, and why open buckets are excluded.

Run: `bundle exec standardrb && bundle exec rake openapi:validate && bundle exec rspec`

Expected: daylight-saving boundaries have no effect, weighted values are correct, incomplete buckets block deletion, and the full push-to-rollup flow passes.

- [ ] **Step 5: Commit rollups and retention**

```bash
git add db/migrate/031_create_sensor_rollups.rb lib/infodash/sources/sensors lib/infodash/jobs/handlers/maintain_source.rb spec/integration/sources/sensors docs/decisions/003-sensor-rollups.md
git commit -m "feat: roll up retained sensor data"
```

## Plan 5 Completion Check

Boot a configured sensor source, submit a mixed batch, replay it, reject a conflicting key, read the RAM snapshot, query raw history, advance the injected clock through closed hourly/daily buckets, run maintenance twice, and prove aggregates are stable and raw deletion occurs only after completion markers. Inspect diagnostics without finding payloads or tokens.
