# InfoDash Durable Jobs and Diagnostics Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Add restart-safe scheduling and background execution plus persistent, sanitized diagnostics that explain why sources are stale.

**Architecture:** SQLite jobs are claimed with expiring random leases by three in-process worker threads. A scheduler converts source runtime state into unique fetch jobs; attempt recording and redaction are shared services used by all later source handlers.

**Tech Stack:** Existing Phase 1 stack; Ruby threads, `Mutex`, `ConditionVariable`, Sequel transactions, and `SecureRandom` from the standard library.

## Global Constraints

- Keep one process with three workers by default.
- Permit only one active job per source and persist all retry/backoff state.
- Use injected `Clock#now` and `Random#rand`; tests must never sleep.
- Never store raw provider bodies, authorization headers, tokens, or sensitive URL parameters in attempts.
- Keep optional job failures from crashing the HTTP request loop.

---

### Task 1: Durable Queue Schema and Atomic Claims

**Files:**
- Create: `db/migrate/010_create_jobs_and_runtime_state.rb`
- Create: `lib/infodash/jobs/job.rb`
- Create: `lib/infodash/jobs/queue.rb`
- Create: `spec/support/thread_helpers.rb`
- Create: `spec/integration/jobs/queue_spec.rb`

**Interfaces:**
- Consumes: shared database and clock.
- Produces: `Queue#enqueue`, `#claim`, `#complete`, `#retry_at`, and `#release_expired` matching the roadmap.

- [ ] **Step 1: Write queue lifecycle and concurrency tests**

```ruby
RSpec.describe InfoDash::Jobs::Queue do
  it "allows exactly one claimant and requires its lease token" do
    id = queue.enqueue(kind: "probe", arguments: {"source_id" => "feed-a"}, available_at: clock.now)
    claims = two_threads { queue.claim(now: clock.now, lease_seconds: 60) }.compact

    expect(claims.map(&:id)).to eq([id])
    expect { queue.complete(id:, lease_token: "wrong") }
      .to raise_error(InfoDash::Jobs::LeaseLost)
  end

  it "reclaims a job after lease expiry" do
    first = queue.claim(now: clock.now, lease_seconds: 60)
    clock.advance(61)
    second = queue.claim(now: clock.now, lease_seconds: 60)
    expect(second.id).to eq(first.id)
    expect(second.lease_token).not_to eq(first.lease_token)
  end
end
```

Run: `bundle exec rspec spec/integration/jobs/queue_spec.rb`

Expected: FAIL because migration `010` and the queue do not exist.

Add `ThreadHelpers#two_threads`, which releases two threads through a barrier and returns both values, and `ThreadHelpers#eventually(timeout: 1)`, which waits on a condition variable signaled by the subject under test. Include the module from `spec_helper`; neither helper calls `sleep`.

```ruby
module ThreadHelpers
  def two_threads(&block)
    ready = Queue.new
    start = Queue.new
    threads = 2.times.map do
      Thread.new do
        ready << true
        start.pop
        block.call
      end
    end
    2.times { ready.pop }
    2.times { start << true }
    threads.map(&:value)
  end

  def eventually(timeout: 1)
    deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + timeout
    loop do
      return yield
    rescue RSpec::Expectations::ExpectationNotMetError
      raise if Process.clock_gettime(Process::CLOCK_MONOTONIC) >= deadline
      Thread.pass
    end
  end
end
```

- [ ] **Step 2: Create job and runtime tables**

Migration `010` creates `jobs` with integer ID, kind, canonical JSON arguments, state, availability, attempts, unique key, lease token/expiry, last error code, and timestamps. Add a partial unique index for non-null active unique keys. Create `source_runtime_states` keyed by source ID with last success/attempt, next run, consecutive failures, attention code, and timestamps.

- [ ] **Step 3: Implement transactional enqueue and claim**

```ruby
def claim(now:, lease_seconds:)
  @db.transaction(mode: :immediate) do
    eligible_state = Sequel.|(
      {state: "queued"},
      Sequel.&({state: "leased"}, Sequel[:lease_expires_at] < now)
    )
    row = @jobs.where(eligible_state).where { available_at <= now }
      .order(:available_at, :id).first
    next unless row

    token = SecureRandom.hex(24)
    updated = @jobs.where(id: row[:id]).update(
      state: "leased", lease_token: token,
      lease_expires_at: now + lease_seconds, attempts: row[:attempts] + 1,
      updated_at: now
    )
    next unless updated == 1
    build_job(@jobs.where(id: row[:id]).first)
  end
end
```

Complete/retry operations update only rows matching both ID and lease token. Canonicalize argument JSON by recursively sorting object keys.

- [ ] **Step 4: Verify queue behavior**

Run: `bundle exec standardrb && bundle exec rspec spec/integration/jobs/queue_spec.rb`

Expected: lease, uniqueness, expiry, and concurrent-claim examples all pass.

- [ ] **Step 5: Commit the durable queue**

```bash
git add db/migrate/010_create_jobs_and_runtime_state.rb lib/infodash/jobs spec/integration/jobs
git commit -m "feat: add durable leased jobs"
```

### Task 2: Retry Policy and Interval Scheduler

**Files:**
- Create: `lib/infodash/clock.rb`
- Create: `lib/infodash/jobs/retry_policy.rb`
- Create: `lib/infodash/jobs/scheduler.rb`
- Create: `lib/infodash/sources/registry.rb`
- Create: `lib/infodash/repositories/source_runtime_repository.rb`
- Create: `spec/unit/sources/registry_spec.rb`
- Create: `spec/unit/jobs/retry_policy_spec.rb`
- Create: `spec/integration/jobs/scheduler_spec.rb`

**Interfaces:**
- Consumes: enabled configured sources, runtime states, queue, clock, and random source.
- Produces: `RetryDecision = Data.define(:retry_at, :attention_code)`, the roadmap `Sources::Registry`, and unique `fetch_source` jobs for registered pull families.

- [ ] **Step 1: Specify exact scheduling rules**

```ruby
RSpec.describe InfoDash::Jobs::RetryPolicy do
  it "uses full-jitter exponential backoff capped at one hour" do
    decision = policy.for_transient(failures: 4, now: time, retry_after: nil)
    expect(decision.retry_at).to eq(time + 40) # injected random returns 40 from 0..80
  end

  it "prefers a valid Retry-After instant" do
    decision = policy.for_transient(failures: 2, now: time, retry_after: time + 300)
    expect(decision.retry_at).to eq(time + 300)
  end

  it "marks configuration failures for attention" do
    expect(policy.for_permanent(code: "invalid_credentials").attention_code)
      .to eq("invalid_credentials")
  end
end
```

Base delay is 5 seconds; exponent is `base * 2^(failures - 1)`; cap is 3600 seconds; jitter is uniform from zero through the capped delay. Accept `Retry-After` only when it is in the future and no more than 24 hours away.

- [ ] **Step 2: Implement retry policy with injected randomness**

```ruby
RetryDecision = Data.define(:retry_at, :attention_code)

def for_transient(failures:, now:, retry_after: nil)
  provider_time = retry_after if retry_after && retry_after > now && retry_after <= now + 86_400
  delay = [5 * (2**(failures - 1)), 3_600].min
  RetryDecision.new(provider_time || now + @random.rand(0..delay), nil)
end
```

- [ ] **Step 3: Implement scheduler idempotency**

Implement `Sources::Registry#register` with duplicate-type rejection and `#fetch` with a typed unknown-source error. Each registration stores the roadmap's `pull`, adapter, repository, snapshot-builder, and retention fields. For each enabled source whose registered family is pull-based and has no `attention_code`, enqueue `fetch_source` at `next_run_at` with unique key `fetch_source:<source-id>`. A first-seen source is immediately eligible. Normal success schedules `completed_at + interval + jitter`, where jitter is uniform within ±5% and never produces a past time.

```ruby
@queue.enqueue(
  kind: "fetch_source",
  arguments: {"source_id" => source.id},
  available_at: state.next_run_at || @clock.now,
  unique_key: "fetch_source:#{source.id}"
)
```

- [ ] **Step 4: Verify deterministic scheduler results**

Run: `bundle exec rspec spec/unit/jobs/retry_policy_spec.rb spec/integration/jobs/scheduler_spec.rb`

Expected: exact backoff timestamps and duplicate-suppression examples pass without sleeping.

- [ ] **Step 5: Commit scheduling policy**

```bash
git add lib/infodash/clock.rb lib/infodash/jobs lib/infodash/sources/registry.rb lib/infodash/repositories/source_runtime_repository.rb spec/unit/jobs spec/unit/sources/registry_spec.rb spec/integration/jobs
git commit -m "feat: schedule polite source retries"
```

### Task 3: Worker Pool, Handler Registry, and Shutdown

**Files:**
- Create: `lib/infodash/jobs/handler_registry.rb`
- Create: `lib/infodash/jobs/worker_pool.rb`
- Create: `lib/infodash/runtime.rb`
- Create: `spec/unit/jobs/handler_registry_spec.rb`
- Create: `spec/integration/jobs/worker_pool_spec.rb`
- Modify: `lib/infodash/boot.rb`

**Interfaces:**
- Consumes: queue, handler registry, clock, logger, configured worker count.
- Produces: `WorkerPool#start`, `#stop(grace_seconds:)`, and `Runtime#shutdown`.

- [ ] **Step 1: Specify handler dispatch and graceful stop**

```ruby
it "stops claiming and waits for active handlers" do
  gate = Queue.new
  registry.register("probe") { |_job| gate.pop }
  pool.start
  eventually { expect(queue.leased_count).to eq(1) }

  stopper = Thread.new { pool.stop(grace_seconds: 2) }
  expect(queue.claim_count).to eq(1)
  gate << true
  expect(stopper.value).to be(true)
end
```

Test unknown handlers retry with `unknown_job_kind`, exceptions never terminate a worker thread, and jobs for the same source cannot execute concurrently.

- [ ] **Step 2: Implement explicit handler registration**

```ruby
class HandlerRegistry
  def initialize
    @handlers = {}
  end

  def register(kind, &handler)
    raise ArgumentError, "duplicate job kind: #{kind}" if @handlers.key?(kind)
    @handlers[kind] = handler
  end

  def fetch(kind)
    @handlers.fetch(kind) { raise UnknownJobKind, kind }
  end
end
```

- [ ] **Step 3: Implement workers with a condition variable**

Each worker repeatedly claims, waits on a `ConditionVariable` for at most the smaller of one second or time until next queued job, dispatches, and completes/retries. Maintain a mutex-protected set of active source IDs. Do not use polling sleeps in tests; inject a wake signal when enqueueing and stopping.

- [ ] **Step 4: Wire runtime startup and shutdown**

`Boot.call` constructs scheduler and worker pool, runs one scheduler tick before readiness, starts exactly `config.worker_count` workers, and installs `TERM`/`INT` handlers that ask `Runtime#shutdown` to stop workers before disconnecting SQLite. Signal handlers only set state/wake threads; they do not perform blocking shutdown inside the trap.

Run: `bundle exec standardrb && bundle exec rspec spec/unit/jobs spec/integration/jobs`

Expected: worker recovery and shutdown examples pass with no leaked threads.

- [ ] **Step 5: Commit worker lifecycle**

```bash
git add lib/infodash/jobs lib/infodash/runtime.rb lib/infodash/boot.rb spec/unit/jobs spec/integration/jobs
git commit -m "feat: run durable worker threads"
```

### Task 4: Attempt Recording and Central Redaction

**Files:**
- Create: `db/migrate/011_create_fetch_attempts.rb`
- Create: `lib/infodash/diagnostics/redactor.rb`
- Create: `lib/infodash/diagnostics/attempt_recorder.rb`
- Create: `lib/infodash/repositories/attempt_repository.rb`
- Create: `spec/unit/diagnostics/redactor_spec.rb`
- Create: `spec/integration/diagnostics/attempt_recorder_spec.rb`

**Interfaces:**
- Consumes: source ID, correlation ID, safe stage metadata, database, clock.
- Produces: `AttemptRecorder#record(source_id:, correlation_id:) { |attempt| ... }` and stage methods.

- [ ] **Step 1: Specify persisted stages and secret removal**

```ruby
it "redacts recursively before persistence" do
  recorder.record(source_id: "feed-a", correlation_id: "corr-1") do |attempt|
    attempt.stage("fetch", metadata: {
      "url" => "https://example.test/feed?api_key=secret",
      "authorization" => "Bearer secret",
      "nested" => {"token" => "secret"}
    })
  end

  json = attempt_repository.first.stages.first.metadata
  expect(json.dig("nested", "token")).to eq("[REDACTED]")
  expect(json["url"]).to eq("https://example.test/feed?api_key=%5BREDACTED%5D")
  expect(json["authorization"]).to eq("[REDACTED]")
end
```

- [ ] **Step 2: Create attempt tables**

Migration `011` creates `fetch_attempts` and `fetch_attempt_stages`, indexed by source/start time and attempt/stage order. Store outcome, classification, safe code/message, HTTP status, duration milliseconds, byte/item counts, and stage metadata JSON. Do not add a raw response column.

- [ ] **Step 3: Implement allowlist-first metadata and recording**

Redactor recursively replaces keys matching `authorization|token|secret|password|cookie|api[-_]?key` case-insensitively and sanitizes configured sensitive query keys. Attempt stage metadata additionally passes an allowlist for stage, status, content type, bytes, item count, validator presence, and timings; unexpected keys are dropped.

- [ ] **Step 4: Verify success and exception recording**

`AttemptRecorder#record` inserts `running`, yields a stage writer, then updates success. It rescues, classifies through an injected classifier, stores a sanitized error, and re-raises so the job policy decides retry behavior.

Run: `bundle exec rspec spec/unit/diagnostics spec/integration/diagnostics`

Expected: success, not-modified, failure, stage order, and redaction examples pass.

- [ ] **Step 5: Commit diagnostics persistence**

```bash
git add db/migrate/011_create_fetch_attempts.rb lib/infodash/diagnostics lib/infodash/repositories/attempt_repository.rb spec/unit/diagnostics spec/integration/diagnostics
git commit -m "feat: record safe fetch diagnostics"
```

### Task 5: Reader and Administrator Diagnostic APIs

**Files:**
- Create: `lib/infodash/diagnostics/service.rb`
- Create: `lib/infodash/api/routes/diagnostics.rb`
- Create: `spec/requests/source_diagnostics_spec.rb`
- Modify: `openapi/openapi.yml`
- Modify: `lib/infodash/api.rb`
- Modify: `lib/infodash/api/routes/health.rb`

**Interfaces:**
- Consumes: policy, source runtime and attempt repositories, worker/scheduler state.
- Produces: profile-scoped sanitized status/history and installation-wide admin diagnostics.

- [ ] **Step 1: Write request tests for role-dependent detail**

```ruby
it "shows safe linked-source attempts to a profile reader" do
  authorize(read_token)
  get "/v1/profiles/home/sources/feed-a/attempts", limit: 20

  expect(last_response.status).to eq(200)
  expect(json.dig("items", 0)).to include("outcome", "error_code", "started_at")
  expect(JSON.generate(json)).not_to include("secret", "backtrace", "response_body")
end

it "denies a reader installation-wide worker details" do
  authorize(read_token)
  get "/v1/admin/runtime"
  expect(last_response.status).to eq(403)
end
```

- [ ] **Step 2: Implement stable cursor pagination**

Attempt history sorts by `(started_at DESC, id DESC)`. Encode the cursor as URL-safe Base64 of JSON containing both values and reject malformed cursors with `422`. Limit defaults to 20 and caps at 100.

- [ ] **Step 3: Add diagnostic routes and schemas**

Add source status, attempt list, attempt detail, and `/v1/admin/runtime`. Reader attempt detail excludes stage metadata not marked reader-safe. Admin detail includes the allowlisted stage metadata but still uses redacted stored values.

- [ ] **Step 4: Extend readiness and verify contracts**

Readiness now checks database, scheduler tick recency, worker count, and queue claim health. Add OpenAPI schemas and run:

```bash
bundle exec standardrb
bundle exec rake openapi:validate
bundle exec rspec
```

Expected: all commands exit zero; unauthorized, reader, and admin examples validate against OpenAPI.

- [ ] **Step 5: Commit diagnostic APIs**

```bash
git add lib/infodash/diagnostics/service.rb lib/infodash/api openapi/openapi.yml spec/requests
git commit -m "feat: expose source attempt history"
```

## Plan 2 Completion Check

Use a test-only `probe` handler that fails twice and succeeds once. Verify three attempts persist, retry times match injected jitter, only one source job runs at once, reader output is sanitized, admin runtime shows three workers, and restarting the runtime after a leased job allows reclaim after expiry. The full suite and OpenAPI validation must pass before Plan 3.
