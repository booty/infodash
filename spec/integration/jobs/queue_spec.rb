# frozen_string_literal: true

require "spec_helper"

# These examples use two real Ruby threads and file-backed SQLite. A mock queue
# cannot prove the immediate transaction prevents two workers leasing one row.
RSpec.describe InfoDash::Jobs::Queue, type: :integration do
  let(:clock) { TestClock.new(Time.utc(2026, 7, 22, 12)) }

  def build_queue(database)
    described_class.new(database, clock: clock)
  end

  it "allows exactly one claimant and requires its lease token" do
    with_test_database do |database|
      queue = build_queue(database)
      id = queue.enqueue(
        kind: "probe",
        arguments: {"source_id" => "feed-a"},
        available_at: clock.now
      )

      claims = two_threads { queue.claim(now: clock.now, lease_seconds: 60) }.compact

      expect(claims.map(&:id)).to eq([id])
      expect(queue.claim_healthy?).to be(true)
      expect { queue.complete(id: id, lease_token: "wrong") }
        .to raise_error(InfoDash::Jobs::LeaseLost)
      expect { queue.complete(id: id, lease_token: claims.first.lease_token) }
        .not_to raise_error
    end
  end

  it "reclaims a job with a new token after lease expiry" do
    with_test_database do |database|
      queue = build_queue(database)
      queue.enqueue(kind: "probe", arguments: {}, available_at: clock.now)
      first = queue.claim(now: clock.now, lease_seconds: 60)

      clock.advance(61)
      second = queue.claim(now: clock.now, lease_seconds: 60)

      expect(second.id).to eq(first.id)
      expect(second.lease_token).not_to eq(first.lease_token)
      expect(second.attempts).to eq(2)
    end
  end

  it "deduplicates active unique keys but permits a new job after completion" do
    with_test_database do |database|
      queue = build_queue(database)
      first = queue.enqueue(
        kind: "fetch_source",
        arguments: {"source_id" => "feed-a"},
        available_at: clock.now,
        unique_key: "fetch_source:feed-a"
      )
      duplicate = queue.enqueue(
        kind: "fetch_source",
        arguments: {"source_id" => "feed-a"},
        available_at: clock.now,
        unique_key: "fetch_source:feed-a"
      )
      job = queue.claim(now: clock.now, lease_seconds: 60)
      queue.complete(id: job.id, lease_token: job.lease_token)
      replacement = queue.enqueue(
        kind: "fetch_source",
        arguments: {"source_id" => "feed-a"},
        available_at: clock.now,
        unique_key: "fetch_source:feed-a"
      )

      expect(duplicate).to eq(first)
      expect(replacement).not_to eq(first)
    end
  end

  it "requeues only through the current lease and can release expired leases" do
    with_test_database do |database|
      queue = build_queue(database)
      id = queue.enqueue(kind: "probe", arguments: {"b" => 2, "a" => 1}, available_at: clock.now)
      job = queue.claim(now: clock.now, lease_seconds: 60)

      expect(job.arguments).to eq("a" => 1, "b" => 2)
      expect do
        queue.retry_at(
          id: id,
          lease_token: "wrong",
          available_at: clock.now + 120,
          error_code: "temporary"
        )
      end.to raise_error(InfoDash::Jobs::LeaseLost)

      clock.advance(61)
      expect(queue.release_expired(now: clock.now)).to eq(1)
      expect(queue.claim(now: clock.now, lease_seconds: 60).id).to eq(id)
    end
  end
end
