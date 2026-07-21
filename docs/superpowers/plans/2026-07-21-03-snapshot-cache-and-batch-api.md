# InfoDash Snapshot Cache and Batch API Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Serve authorized multi-source current views entirely from bounded RAM after startup, with per-source freshness, health, versions, and conditional HTTP responses.

**Architecture:** Source-family builders return deeply frozen `Snapshot` values. A mutex-protected cache atomically swaps whole values, warms from SQLite before readiness, and uses a durable repair job after refresh failure. The batch service authorizes links before reading the cache.

**Tech Stack:** Existing stack plus Ruby `Data`, `Mutex`, `Digest`, and canonical JSON serialization.

## Global Constraints

- Do not query SQLite or perform external I/O on a warmed snapshot request.
- Never expose an unauthorized source's existence through timing or errors.
- Bound item count and serialized bytes per source.
- Return source-specific `as_of` values; do not synthesize global consistency.
- Keep snapshots deeply immutable and replacements atomic.

---

### Task 1: Snapshot Value, Builder Registry, and Atomic Cache

**Files:**
- Create: `lib/infodash/snapshots/snapshot.rb`
- Create: `lib/infodash/snapshots/builder_registry.rb`
- Create: `lib/infodash/snapshots/cache.rb`
- Create: `lib/infodash/util/deep_freeze.rb`
- Create: `spec/unit/snapshots/cache_spec.rb`
- Create: `spec/unit/snapshots/builder_registry_spec.rb`

**Interfaces:**
- Consumes: registered builder callables.
- Produces: roadmap `Snapshot` and `Cache` APIs.

- [ ] **Step 1: Specify immutability and atomic replacement**

```ruby
it "returns one complete immutable version during replacement" do
  cache.replace(snapshot("source-a", version: 1, data: {"items" => [1]}))
  observed = Queue.new
  reader = Thread.new { 1_000.times { observed << cache.fetch("source-a") } }
  cache.replace(snapshot("source-a", version: 2, data: {"items" => [2]}))
  reader.join

  values = 1_000.times.map { observed.pop }
  expect(values.map(&:version).uniq).to match_array([1, 2])
  expect(values).to all(satisfy { |value| value.data.frozen? && value.data["items"].frozen? })
end
```

- [ ] **Step 2: Implement canonical snapshot construction**

```ruby
Snapshot = Data.define(:source_id, :version, :as_of, :health, :data, :etag) do
  def self.build(source_id:, version:, as_of:, health:, data:)
    frozen_health = Util::DeepFreeze.call(health)
    frozen_data = Util::DeepFreeze.call(data)
    body = JSON.generate({source_id:, version:, as_of: as_of.iso8601, health: frozen_health, data: frozen_data})
    new(source_id, version, as_of.utc, frozen_health, frozen_data,
      %Q("#{Digest::SHA256.hexdigest(body)}")).freeze
  end
end
```

Canonical JSON requires recursively sorted object keys so equivalent data produces the same ETag.

- [ ] **Step 3: Implement mutex-protected copy-on-write cache**

`replace` validates source ID and frozen state, then swaps a copied map under one mutex. `fetch` returns the immutable value or `nil`. `fetch_many` captures one map reference and returns values in requested order; it raises `SnapshotMissing` listing no source details in its public message when any requested value is absent. `delete` uses the same copy-on-write rule to remove one disabled or purged source.

- [ ] **Step 4: Verify cache tests**

Run: `bundle exec standardrb && bundle exec rspec spec/unit/snapshots`

Expected: immutability, ETag determinism, registration, replacement, and concurrency examples pass.

- [ ] **Step 5: Commit snapshot primitives**

```bash
git add lib/infodash/snapshots lib/infodash/util spec/unit/snapshots
git commit -m "feat: add immutable snapshot cache"
```

### Task 2: Warm-Up, Refresh, and Durable Repair

**Files:**
- Create: `lib/infodash/snapshots/service.rb`
- Create: `lib/infodash/snapshots/warmup.rb`
- Create: `lib/infodash/jobs/handlers/rebuild_snapshot.rb`
- Create: `spec/integration/snapshots/warmup_spec.rb`
- Create: `spec/integration/snapshots/repair_spec.rb`
- Modify: `lib/infodash/boot.rb`
- Modify: `lib/infodash/jobs/handler_registry.rb`

**Interfaces:**
- Consumes: source registry, source repository, cache, queue, clock.
- Produces: `SnapshotService#refresh(source_id)` and readiness-aware `Warmup#call`.

- [ ] **Step 1: Specify required warm-up and failed refresh behavior**

```ruby
it "keeps the old snapshot and queues repair when rebuilding fails after commit" do
  cache.replace(snapshot("source-a", version: 7))
  builder.fail_with(StandardError.new("builder failed"))

  expect { service.refresh("source-a") }.to raise_error(InfoDash::Snapshots::RefreshFailed)
  expect(cache.fetch("source-a").version).to eq(7)
  expect(queue).to have_unique_job("rebuild_snapshot", "snapshot:source-a")
end
```

- [ ] **Step 2: Implement refresh ordering**

```ruby
def refresh(source_id)
  source = @sources.find(source_id)
  builder = @builders.fetch(source.type)
  next_version = (@cache.fetch(source_id)&.version || 0) + 1
  snapshot = builder.call(source:, version: next_version, as_of: @clock.now)
  @cache.replace(snapshot)
rescue StandardError => error
  @queue.enqueue(kind: "rebuild_snapshot", arguments: {"source_id" => source_id},
    available_at: @clock.now, unique_key: "snapshot:#{source_id}")
  raise RefreshFailed, error.message
end
```

The production method must not expose raw exception messages through HTTP; the recorder classifies and sanitizes them.

- [ ] **Step 3: Implement startup warm-up**

Warm every enabled configured source using its registered builder. Disabled sources are not cached. Missing builders or failed required builds fail core readiness and startup with source ID and safe error code in logs. An enabled source with no records still receives an empty healthy snapshot.

- [ ] **Step 4: Register repair handler and verify recovery**

The repair handler calls `refresh`, completes on success, and uses normal job retry policy on failure. `Boot.call` performs warm-up after reconciliation and before reporting ready, then starts workers.

Run: `bundle exec rspec spec/integration/snapshots`

Expected: empty warm-up, full warm-up, startup failure, stale preservation, and eventual repair examples pass.

- [ ] **Step 5: Commit cache lifecycle**

```bash
git add lib/infodash/snapshots lib/infodash/jobs/handlers/rebuild_snapshot.rb lib/infodash/boot.rb lib/infodash/jobs/handler_registry.rb spec/integration/snapshots
git commit -m "feat: warm and repair snapshots"
```

### Task 3: Authorized Multi-Source Snapshot Service

**Files:**
- Create: `lib/infodash/snapshots/batch_service.rb`
- Create: `spec/unit/snapshots/batch_service_spec.rb`
- Modify: `lib/infodash/auth/policy.rb`

**Interfaces:**
- Consumes: request context, profile ID, requested IDs, policy, cache.
- Produces: `BatchResult = Data.define(:profile_id, :sources, :etag)`.

- [ ] **Step 1: Specify authorization before cache access**

```ruby
it "authorizes every source before touching the cache" do
  expect(cache).not_to receive(:fetch_many)

  expect {
    service.call(context:, profile_id: "home", source_ids: ["allowed", "private"])
  }.to raise_error(InfoDash::Auth::Forbidden)
end
```

Also test duplicate source IDs, empty requests, more than 100 IDs, missing cached values, and deterministic response order.

- [ ] **Step 2: Implement request normalization**

Accept one to 100 unique stable source IDs. Preserve the first-requested order. Reject duplicates rather than silently changing cache/ETag semantics. Call `Policy#authorize!` for every ID before `Cache#fetch_many`.

- [ ] **Step 3: Compute the aggregate ETag**

```ruby
etag_input = snapshots.map { |snapshot| "#{snapshot.source_id}:#{snapshot.etag}" }.join("\n")
etag = %Q("#{Digest::SHA256.hexdigest(etag_input)}")
BatchResult.new(profile_id, snapshots.freeze, etag).freeze
```

- [ ] **Step 4: Verify no repository access**

The service constructor receives no database or repository. The unit test must fail if a repository double is introduced. Run `bundle exec rspec spec/unit/snapshots/batch_service_spec.rb` and expect all examples to pass.

- [ ] **Step 5: Commit the batch service**

```bash
git add lib/infodash/snapshots/batch_service.rb lib/infodash/auth/policy.rb spec/unit/snapshots/batch_service_spec.rb
git commit -m "feat: authorize snapshot batches"
```

### Task 4: Snapshot HTTP Endpoint and Conditional Requests

**Files:**
- Create: `lib/infodash/api/routes/snapshots.rb`
- Create: `spec/requests/snapshots_spec.rb`
- Modify: `lib/infodash/api.rb`
- Modify: `openapi/openapi.yml`

**Interfaces:**
- Consumes: batch service and request context.
- Produces: `GET /v1/profiles/{profile_id}/snapshot?sources=id1,id2`.

- [ ] **Step 1: Specify response shape and 304 behavior**

```ruby
it "serves per-source freshness and honors If-None-Match" do
  get "/v1/profiles/home/snapshot", sources: "feed-a,sensor-a"
  expect(last_response.status).to eq(200)
  etag = last_response.headers.fetch("ETag")
  expect(json.fetch("sources").map { |item| item.fetch("id") }).to eq(%w[feed-a sensor-a])

  header "If-None-Match", etag
  get "/v1/profiles/home/snapshot", sources: "feed-a,sensor-a"
  expect(last_response.status).to eq(304)
  expect(last_response.body).to be_empty
end
```

- [ ] **Step 2: Implement route-only transport logic**

Split the comma-separated parameter, reject blank segments, call `BatchService`, compare ETags exactly according to HTTP semantics, and serialize each snapshot as `id`, `version`, `as_of`, `health`, and `data`. Set `Cache-Control: private, no-cache` so clients revalidate rather than reuse indefinitely.

- [ ] **Step 3: Extend OpenAPI**

Define the source ID list constraints, `200`, `304`, `401`, `403`, `404`, and `422`; make `as_of` a `date-time`; and model `data` as a source-family discriminator that later plans extend.

- [ ] **Step 4: Run contract and full tests**

Run: `bundle exec standardrb && bundle exec rake openapi:validate && bundle exec rspec`

Expected: all commands exit zero and request examples make no repository calls after setup.

- [ ] **Step 5: Commit snapshot API**

```bash
git add lib/infodash/api openapi/openapi.yml spec/requests/snapshots_spec.rb
git commit -m "feat: serve cached source batches"
```

### Task 5: Cache Diagnostics and Benchmark Harness

**Files:**
- Create: `spec/performance/snapshot_benchmark.rb`
- Create: `lib/tasks/benchmark.rake`
- Modify: `lib/infodash/diagnostics/service.rb`
- Modify: `lib/infodash/api/routes/diagnostics.rb`
- Modify: `Rakefile`
- Create: `docs/operations/performance.md`

**Interfaces:**
- Consumes: cache inventory and batch endpoint.
- Produces: admin cache diagnostics and non-gating reproducible benchmark output.

- [ ] **Step 1: Specify safe cache diagnostics**

Admin runtime output includes source count, total estimated serialized bytes, oldest/newest `as_of`, missing enabled IDs, and stale source IDs. It never includes cached source data.

- [ ] **Step 2: Implement bounded cache inventory**

Cache tracks serialized byte size stored on each snapshot and total size during replacement. Enforce per-source `snapshot_max_bytes` from configuration; a builder exceeding it fails refresh with `snapshot_too_large` and leaves the old snapshot intact.

- [ ] **Step 3: Build the non-gating benchmark**

The harness creates 100 deterministic in-memory snapshots, authorizes one profile, runs 20 Ruby threads issuing one Rack request per iteration for a fixed duration, and reports request count, p50, p95, p99, errors, and process RSS. It never calls external services.

Run: `bundle exec rake benchmark:snapshots DURATION=10`

Expected: a JSON report is written under `tmp/benchmarks/`; the command exits nonzero only for request errors, not for missing aspirational latency/RSS targets.

- [ ] **Step 4: Document Pi procedure and verify full suite**

Document the aspirational 100-source/20-client/p95-below-50-ms/RSS-below-1-GB target, exact command, warm-up requirement, and why it is not a release gate.

Run: `bundle exec standardrb && bundle exec rspec && bundle exec rake openapi:validate`

Expected: all commands exit zero.

- [ ] **Step 5: Commit diagnostics and benchmark**

```bash
git add lib/infodash/snapshots lib/infodash/diagnostics lib/infodash/api/routes/diagnostics.rb lib/tasks/benchmark.rake Rakefile spec/performance docs/operations/performance.md
git commit -m "test: benchmark snapshot read path"
```

## Plan 3 Completion Check

Boot with deterministic empty builders for two linked sources. Confirm readiness waits for warm-up, a batch read returns both snapshots without SQL, the same ETag returns `304`, unauthorized source combinations never touch the cache, a failed rebuild serves the stale version and queues repair, and admin diagnostics report cache bounds without data. Stop before adding real source families.
