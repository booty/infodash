# frozen_string_literal: true

module InfoDash
  module Jobs
    # Minimal dependency-free operational logger. Exception messages are omitted
    # because provider errors may contain credentials or sensitive URLs.
    class StderrLogger
      def error(event)
        warn JSON.generate({level: "error"}.merge(event))
      end
    end

    # A bounded in-process pool executes leased jobs. SQLite retains durability;
    # Mutex/ConditionVariable coordinate only this process's wakeups, shutdown,
    # and per-source exclusion.
    class WorkerPool
      WAIT_CEILING_SECONDS = 1.0
      SOURCE_BUSY_DELAY_SECONDS = 1

      attr_reader :size

      def initialize(
        queue:,
        handlers:,
        size:,
        clock: Clock.new,
        logger: StderrLogger.new,
        lease_seconds: 60,
        retry_policy: RetryPolicy.new
      )
        @queue = queue
        @handlers = handlers
        @size = size
        @clock = clock
        @logger = logger
        @lease_seconds = lease_seconds
        @retry_policy = retry_policy
        @mutex = Mutex.new
        @condition = ConditionVariable.new
        @threads = []
        @active_sources = Set.new
        @active_jobs = 0
        @stopping = false
        @queue.subscribe { wake }
      end

      def start
        @mutex.synchronize do
          raise "worker pool already started" unless @threads.empty?

          @stopping = false
          @threads = size.times.map do |index|
            Thread.new { worker_loop }.tap do |thread|
              thread.name = "infodash-worker-#{index + 1}"
            end
          end
        end
        self
      end

      def stop(grace_seconds:)
        threads = @mutex.synchronize do
          @stopping = true
          @condition.broadcast
          @threads.dup
        end
        deadline = monotonic_now + grace_seconds
        graceful = threads.all? do |thread|
          remaining = [deadline - monotonic_now, 0].max
          thread.join(remaining)
        end
        threads.each { |thread| thread.kill if thread.alive? }
        threads.each(&:join)
        @mutex.synchronize { @threads.clear }
        graceful
      end

      def wake
        @mutex.synchronize { @condition.broadcast }
      end

      def worker_count
        @mutex.synchronize { @threads.count(&:alive?) }
      end

      def active_count
        @mutex.synchronize { @active_jobs }
      end

      private

      def worker_loop
        loop do
          break if stopping?

          job = @queue.claim(now: @clock.now, lease_seconds: @lease_seconds)
          job ? perform(job) : wait_for_work
        rescue => error
          log_error("worker_loop_error", error: error)
          wait_for_work
        end
      end

      def perform(job)
        source_id = job.arguments["source_id"]
        if source_id && !reserve_source(source_id)
          retry_job(job, code: "source_busy", delay: SOURCE_BUSY_DELAY_SECONDS)
          return
        end

        @mutex.synchronize { @active_jobs += 1 }
        begin
          @handlers.fetch(job.kind).call(job)
          @queue.complete(id: job.id, lease_token: job.lease_token)
        rescue UnknownJobKind => error
          log_error("unknown_job_kind", job: job, error: error)
          retry_transient(job, code: "unknown_job_kind")
        rescue LeaseLost => error
          log_error("lease_lost", job: job, error: error)
        rescue => error
          log_error("handler_error", job: job, error: error)
          retry_transient(job, code: "handler_error")
        ensure
          @mutex.synchronize { @active_jobs -= 1 }
          release_source(source_id) if source_id
        end
      end

      def retry_job(job, code:, delay:)
        @queue.retry_at(
          id: job.id,
          lease_token: job.lease_token,
          available_at: @clock.now + delay,
          error_code: code
        )
      rescue LeaseLost => error
        log_error("lease_lost", job: job, error: error)
      end

      def retry_transient(job, code:)
        decision = @retry_policy.for_transient(failures: job.attempts, now: @clock.now)
        @queue.retry_at(
          id: job.id,
          lease_token: job.lease_token,
          available_at: decision.retry_at,
          error_code: code
        )
      rescue LeaseLost => error
        log_error("lease_lost", job: job, error: error)
      end

      def reserve_source(source_id)
        @mutex.synchronize do
          next false if @active_sources.include?(source_id)

          @active_sources.add(source_id)
          true
        end
      end

      def release_source(source_id)
        @mutex.synchronize do
          @active_sources.delete(source_id)
          @condition.broadcast
        end
      end

      def wait_for_work
        timeout = wait_timeout
        @mutex.synchronize do
          @condition.wait(@mutex, timeout) unless @stopping
        end
      end

      def wait_timeout
        next_at = @queue.next_available_at
        return WAIT_CEILING_SECONDS unless next_at

        (next_at - @clock.now).clamp(0, WAIT_CEILING_SECONDS)
      end

      def stopping?
        @mutex.synchronize { @stopping }
      end

      def log_error(code, error:, job: nil)
        @logger.error({
          code: code,
          job_id: job&.id,
          job_kind: job&.kind,
          error_class: error.class.name
        })
      end

      def monotonic_now
        Process.clock_gettime(Process::CLOCK_MONOTONIC)
      end
    end
  end
end
