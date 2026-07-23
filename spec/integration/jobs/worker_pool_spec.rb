# frozen_string_literal: true

require "spec_helper"

# Real threads plus SQLite leases prove shutdown and recovery behavior across the
# same boundaries used in production. Queue signals replace polling sleeps.
RSpec.describe InfoDash::Jobs::WorkerPool, type: :integration do
  let(:clock) { TestClock.new(Time.utc(2026, 7, 22, 12)) }
  let(:logger) do
    Class.new do
      def error(*) = nil
    end.new
  end

  def build_pool(queue:, registry:, size: 1)
    described_class.new(
      queue: queue,
      handlers: registry,
      clock: clock,
      logger: logger,
      size: size,
      lease_seconds: 60
    )
  end

  it "wakes an idle worker when a job is enqueued" do
    with_test_database do |database|
      queue = InfoDash::Jobs::Queue.new(database, clock: clock)
      registry = InfoDash::Jobs::HandlerRegistry.new
      registry.register("probe") { |_job| true }
      pool = build_pool(queue: queue, registry: registry)
      pool.start

      id = queue.enqueue(kind: "probe", arguments: {}, available_at: clock.now)

      eventually(timeout: 0.2) do
        expect(database[:jobs].where(id: id).get(:state)).to eq("completed")
      end
    ensure
      pool&.stop(grace_seconds: 1)
    end
  end

  it "stops claiming and waits for an active handler" do
    with_test_database do |database|
      queue = InfoDash::Jobs::Queue.new(database, clock: clock)
      registry = InfoDash::Jobs::HandlerRegistry.new
      gate = ::Queue.new
      registry.register("probe") { |_job| gate.pop }
      queue.enqueue(kind: "probe", arguments: {}, available_at: clock.now)
      pool = build_pool(queue: queue, registry: registry)
      pool.start
      eventually { expect(queue.leased_count).to eq(1) }
      expect(pool.active_count).to eq(1)

      stopper = Thread.new { pool.stop(grace_seconds: 2) }
      gate << true

      expect(stopper.value).to be(true)
      expect(database[:jobs].where(state: "completed").count).to eq(1)
      expect(pool.worker_count).to eq(0)
    ensure
      pool&.stop(grace_seconds: 0)
    end
  end

  it "retries unknown kinds and exceptions without terminating the worker" do
    with_test_database do |database|
      queue = InfoDash::Jobs::Queue.new(database, clock: clock)
      registry = InfoDash::Jobs::HandlerRegistry.new
      calls = 0
      registry.register("flaky") do |_job|
        calls += 1
        raise "boom" if calls == 1
      end
      unknown_id = queue.enqueue(kind: "missing", arguments: {}, available_at: clock.now)
      failed_id = queue.enqueue(kind: "flaky", arguments: {}, available_at: clock.now)
      success_id = queue.enqueue(kind: "flaky", arguments: {}, available_at: clock.now)
      pool = build_pool(queue: queue, registry: registry)

      pool.start

      eventually do
        expect(database[:jobs].where(id: unknown_id).get(:last_error_code)).to eq("unknown_job_kind")
        expect(database[:jobs].where(id: failed_id).get(:last_error_code)).to eq("handler_error")
        expect(database[:jobs].where(id: success_id).get(:state)).to eq("completed")
      end
      expect(pool.worker_count).to eq(1)
    ensure
      pool&.stop(grace_seconds: 1)
    end
  end

  it "never runs two handlers for the same source concurrently" do
    with_test_database do |database|
      queue = InfoDash::Jobs::Queue.new(database, clock: clock)
      registry = InfoDash::Jobs::HandlerRegistry.new
      entered = ::Queue.new
      release = ::Queue.new
      lock = Mutex.new
      active = 0
      maximum = 0
      registry.register("probe") do |_job|
        lock.synchronize do
          active += 1
          maximum = [maximum, active].max
        end
        entered << true
        release.pop
      ensure
        lock.synchronize { active -= 1 }
      end
      2.times do
        queue.enqueue(
          kind: "probe",
          arguments: {"source_id" => "feed-a"},
          available_at: clock.now
        )
      end
      pool = build_pool(queue: queue, registry: registry, size: 2)
      pool.start

      entered.pop
      expect(maximum).to eq(1)
      release << true
      clock.advance(1)
      pool.wake
      entered.pop
      release << true
      eventually { expect(database[:jobs].where(state: "completed").count).to eq(2) }
      expect(maximum).to eq(1)
    ensure
      pool&.stop(grace_seconds: 1)
    end
  end
end
