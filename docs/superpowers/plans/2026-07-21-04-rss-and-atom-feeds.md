# InfoDash RSS and Atom Feeds Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Implement a polite, idempotent RSS/Atom pull source from scheduled HTTP fetch through SQLite, diagnostics, snapshots, and paginated history.

**Architecture:** A shared HTTP policy fetches bounded feed documents with validators. The feed adapter parses provider data into an immutable change set; a feed service applies all upserts in one transaction and refreshes the source snapshot only after commit.

**Tech Stack:** Existing stack plus HTTPX 1.8 and RSS 0.3.

## Global Constraints

- Do not fetch linked article pages.
- Use conditional requests, explicit timeouts, redirect limits, response-size limits, and an identifiable user agent.
- Reject a whole change set on parse, validation, identity collision, or persistence failure.
- Keep prior records and snapshot on fetch failure or `304 Not Modified`.
- Store only feed-provided fields and sanitized attempt metadata.

---

### Task 1: Feed Schema and Typed Repository

**Files:**
- Modify: `Gemfile`
- Create: `db/migrate/020_create_feeds.rb`
- Create: `lib/infodash/sources/feeds/entry.rb`
- Create: `lib/infodash/sources/feeds/repository.rb`
- Create: `spec/integration/sources/feeds/repository_spec.rb`

**Interfaces:**
- Consumes: source IDs and SQLite.
- Produces: `FeedEntry`, `Repository#apply(change_set)`, `#latest`, and cursor-based `#history`.

- [ ] **Step 1: Add dependencies and failing repository specs**

Add `gem "httpx", "~> 1.8"` and `gem "rss", "~> 0.3"`, then lock all roadmap platforms.

```ruby
it "upserts current state while preserving observation timestamps" do
  repository.apply(change_set(entry("post-1", title: "First"), observed_at: t1))
  repository.apply(change_set(entry("post-1", title: "Edited"), observed_at: t2))
  stored = repository.find(source_id: "feed-a", external_id: "post-1")

  expect(stored.title).to eq("Edited")
  expect(stored.first_seen_at).to eq(t1)
  expect(stored.last_seen_at).to eq(t2)
  expect(stored.updated_at).to eq(t2)
end
```

- [ ] **Step 2: Create migration `020`**

Create `feeds` keyed by source ID with URL, title, site URL, ETag, Last-Modified, last observed timestamp, and timestamps. Create `feed_entries` with source ID, external ID, title, URL, author, summary, content, published/modified timestamps, first/last seen, updated timestamp, and a canonical content fingerprint. Add unique `(source_id, external_id)` and indexes for `(source_id, published_at DESC, id DESC)` and `(source_id, last_seen_at)`.

- [ ] **Step 3: Implement one-transaction application**

```ruby
def apply(change_set)
  @db.transaction do
    change_set.changes.each do |change|
      raise InvalidOperation, change.operation unless change.operation == "upsert"
      upsert_entry(change_set.source_id, change.external_id, change.attributes, change_set.observed_at)
    end
    update_feed_metadata(change_set)
  end
end
```

Detect one external ID mapping to conflicting canonical URLs within a change set and raise `IdentityCollision` before opening the transaction.

- [ ] **Step 4: Verify migration and repository**

Run: `bundle exec rake db:migrate APP_ENV=test && bundle exec rspec spec/integration/sources/feeds/repository_spec.rb`

Expected: insertion, idempotent replay, mutation, identity collision, ordering, and cursor examples pass.

- [ ] **Step 5: Commit feed persistence**

```bash
git add Gemfile Gemfile.lock db/migrate/020_create_feeds.rb lib/infodash/sources/feeds spec/integration/sources/feeds
git commit -m "feat: persist current feed entries"
```

### Task 2: Bounded HTTP Client and Feed Adapter

**Files:**
- Create: `lib/infodash/http/client.rb`
- Create: `lib/infodash/http/result.rb`
- Create: `lib/infodash/sources/feeds/adapter.rb`
- Create: `lib/infodash/sources/change.rb`
- Create: `spec/support/fake_http_server.rb`
- Create: `spec/unit/http/client_spec.rb`
- Create: `spec/unit/sources/feeds/adapter_spec.rb`
- Create: `spec/fixtures/feeds/rss.xml`
- Create: `spec/fixtures/feeds/atom.xml`

**Interfaces:**
- Consumes: URL, stored ETag/Last-Modified, source settings, clock.
- Produces: `Http::Result`, `FeedFetchResult`, and roadmap `ChangeSet` without database access.

- [ ] **Step 1: Specify polite HTTP behavior**

Test connect timeout 3 seconds, request timeout 10 seconds, maximum five redirects, maximum 2 MiB body, user agent `InfoDash/<version> (+configured-contact)`, conditional headers, `304`, `429 Retry-After`, redirect-to-private-host rejection after initial URL validation, and content types compatible with XML feeds.

- [ ] **Step 2: Implement result and client boundary**

```ruby
Result = Data.define(:status, :headers, :body, :bytes, :duration_ms, :retry_after) do
  def not_modified? = status == 304
  def success? = status.between?(200, 299)
end

FeedFetchResult = Data.define(:status, :change_set, :http_result) do
  def not_modified? = status == "not_modified"
end
```

Stream chunks into a binary string and abort before exceeding the configured limit. Return safe normalized headers only: content type, ETag, Last-Modified, Retry-After, and final URL without sensitive query values.

- [ ] **Step 3: Parse RSS and Atom into one entry shape**

```ruby
def call(source:, validators:)
  result = @http.get(source.settings.fetch("url"), validators:)
  return FeedFetchResult.new("not_modified", nil, result).freeze if result.not_modified?
  raise HttpFailure.from(result) unless result.success?

  feed = RSS::Parser.parse(result.body, false)
  changes = feed.items.map { |item| Change.new("upsert", external_id(item), attributes(item)) }
  change_set = ChangeSet.new(source.id, @clock.now, changes.freeze, feed_metadata(feed, result)).freeze
  FeedFetchResult.new("changed", change_set, result).freeze
end
```

External ID priority is Atom ID, RSS GUID, canonicalized absolute link, then SHA-256 of title/published/content. Record which strategy was used in safe metadata. Reject entries lacking enough material for a deterministic fallback.

- [ ] **Step 4: Verify parser fixtures and no persistence coupling**

Run: `bundle exec standardrb && bundle exec rspec spec/unit/http spec/unit/sources/feeds`

Expected: both formats normalize identically where fields overlap, malformed XML fails safely, and adapter constants do not reference Sequel or repositories.

- [ ] **Step 5: Commit fetch and parsing**

```bash
git add lib/infodash/http lib/infodash/sources spec/support/fake_http_server.rb spec/unit/http spec/unit/sources spec/fixtures/feeds
git commit -m "feat: fetch and normalize feeds"
```

### Task 3: Scheduled Fetch Handler and Failure Classification

**Files:**
- Create: `lib/infodash/sources/feeds/fetch_service.rb`
- Create: `lib/infodash/jobs/handlers/fetch_source.rb`
- Create: `lib/infodash/http/error_classifier.rb`
- Create: `spec/integration/sources/feeds/fetch_service_spec.rb`
- Modify: `lib/infodash/jobs/handler_registry.rb`
- Modify: `lib/infodash/sources/registry.rb`

**Interfaces:**
- Consumes: adapter, repository, attempt recorder, runtime repository, retry policy, snapshot service.
- Produces: working `fetch_source` jobs for source type `feed`.

- [ ] **Step 1: Specify atomic success, not-modified, and failure**

Tests prove success records fetch/parse/persist/snapshot stages; `304` records not-modified and advances schedule without writes; parse failure leaves records/snapshot unchanged; `401/403` sets attention; `429/5xx/timeouts` use retry policy; and a committed write plus failed snapshot queues repair.

- [ ] **Step 2: Implement orchestrated fetch service**

```ruby
def call(source)
  @attempts.record(source_id: source.id, correlation_id: @ids.call) do |attempt|
    fetch_result = attempt.stage("fetch") { @adapter.call(source:, validators: @repository.validators(source.id)) }
    return mark_not_modified(source, attempt) if fetch_result.not_modified?
    attempt.stage("persist") { @repository.apply(fetch_result.change_set) }
    attempt.stage("snapshot") { @snapshots.refresh(source.id) }
    @runtime.mark_success(source.id, completed_at: @clock.now, interval: source.schedule)
  end
end
```

- [ ] **Step 3: Implement safe failure classification**

Map DNS/connect/read errors and `408/425/429/500..599` to transient; `401/403`, invalid URL, unsupported scheme/type, and deterministic config errors to attention; XML and record validation to data errors. Extract only valid bounded Retry-After values.

- [ ] **Step 4: Register source and job handlers**

The source registry entry for `feed` includes adapter, repository, snapshot builder, retention handler, and `pull: true`. The generic fetch handler resolves source, checks enabled/type, and delegates through the registered fetch service.

Run: `bundle exec rspec spec/integration/sources/feeds/fetch_service_spec.rb spec/integration/jobs`

Expected: all stage, retry, and state-transition examples pass.

- [ ] **Step 5: Commit feed job integration**

```bash
git add lib/infodash/sources/feeds/fetch_service.rb lib/infodash/jobs/handlers/fetch_source.rb lib/infodash/http/error_classifier.rb lib/infodash/jobs/handler_registry.rb lib/infodash/sources/registry.rb spec/integration/sources/feeds
git commit -m "feat: schedule feed refreshes"
```

### Task 4: Feed Snapshot and History API

**Files:**
- Create: `lib/infodash/sources/feeds/snapshot_builder.rb`
- Create: `lib/infodash/sources/feeds/history_service.rb`
- Create: `lib/infodash/api/routes/feeds.rb`
- Create: `spec/unit/sources/feeds/snapshot_builder_spec.rb`
- Create: `spec/requests/feed_history_spec.rb`
- Modify: `openapi/openapi.yml`
- Modify: `lib/infodash/api.rb`

**Interfaces:**
- Consumes: feed repository, snapshot limits, policy.
- Produces: feed snapshot discriminator and `GET /v1/profiles/{profile}/sources/{source}/feed-entries`.

- [ ] **Step 1: Specify bounded snapshot fields**

Snapshot data includes `type: "feed"`, feed title/site URL, and newest entries with external ID, title, link, author, summary, and timestamps. It excludes full content from the eager snapshot. Default entry count is 30, configurable from 1 to 200, and always subject to cache byte limits.

- [ ] **Step 2: Implement builder and stable ordering**

Sort by provider published time descending with first-seen and database ID tie-breakers. Snapshot `as_of` is the successful observation time, not build time. Health incorporates last success, last attempt outcome, and stale flag.

- [ ] **Step 3: Implement authorized history**

History uses `(published_at, id)` cursor pagination, default 50, maximum 200. Optional `before`/`after` filters parse RFC 3339 UTC values. Full feed-provided content appears only in single-entry detail, not list results.

- [ ] **Step 4: Extend OpenAPI and run the full suite**

Run: `bundle exec standardrb && bundle exec rake openapi:validate && bundle exec rspec`

Expected: snapshots, pagination ties, auth, conditional batch reads, and contract examples pass.

- [ ] **Step 5: Commit feed reads**

```bash
git add lib/infodash/sources/feeds lib/infodash/api openapi/openapi.yml spec/unit/sources/feeds spec/requests/feed_history_spec.rb
git commit -m "feat: serve feed snapshots and history"
```

### Task 5: Feed Retention and End-to-End Verification

**Files:**
- Create: `lib/infodash/sources/feeds/retention.rb`
- Create: `spec/integration/sources/feeds/retention_spec.rb`
- Create: `spec/integration/sources/feeds/end_to_end_spec.rb`
- Create: `docs/decisions/002-source-module-contract.md`
- Modify: `lib/infodash/jobs/handler_registry.rb`

**Interfaces:**
- Consumes: source retention seconds, repository, snapshot service.
- Produces: idempotent `retain_source` behavior for feeds.

- [ ] **Step 1: Specify expiration boundaries**

Delete entries where `last_seen_at < now - retention_seconds`; retain exact-boundary rows; operate in batches of 500; refresh once after all batches; and leave disabled sources under their last active policy.

- [ ] **Step 2: Implement batched retention handler**

```ruby
def call(source:, now:)
  deleted = 0
  loop do
    count = @repository.delete_expired(source.id, before: now - source.retention, limit: 500)
    deleted += count
    break if count < 500
  end
  @snapshots.refresh(source.id) if deleted.positive?
  deleted
end
```

- [ ] **Step 3: Exercise the complete feed flow**

The end-to-end spec boots a real temporary app, serves RSS from the fake HTTP server, lets the scheduler/worker fetch it, polls only internal state (not wall-clock sleep), reads the snapshot and history APIs, edits one entry, returns `304`, triggers a `500`, inspects sanitized attempts, advances retention time, and verifies expiration.

- [ ] **Step 4: Record source contract ADR and verify**

ADR 002 records explicit boot registration, adapter/change-set/repository/snapshot/retention boundaries, rejected dynamic plugins, and consequences.

Run: `bundle exec standardrb && bundle exec rake openapi:validate && bundle exec rspec`

Expected: all commands exit zero.

- [ ] **Step 5: Commit retention and vertical slice**

```bash
git add lib/infodash/sources/feeds/retention.rb lib/infodash/jobs/handler_registry.rb spec/integration/sources/feeds docs/decisions/002-source-module-contract.md
git commit -m "feat: complete feed vertical slice"
```

## Plan 4 Completion Check

Configure one real-safe test feed. Verify first fetch stores entries, the next request sends validators, `304` advances health without duplicates, edits update current state, eager snapshots omit full content, history paginates stably, failures are visible through diagnostics, and expired entries are pruned. No linked pages are requested.
