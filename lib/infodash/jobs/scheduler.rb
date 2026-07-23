# frozen_string_literal: true

module InfoDash
  module Jobs
    # Scheduler translates source/runtime state into unique durable jobs. It does
    # not execute adapters; separating eligibility from execution makes repeated
    # ticks and restarts safe.
    class Scheduler
      JITTER_PERCENT = 0.05

      attr_reader :last_tick_at

      def initialize(queue:, runtime_states:, registry:, clock: Clock.new, random: Random.new)
        @queue = queue
        @runtime_states = runtime_states
        @registry = registry
        @clock = clock
        @random = random
      end

      def tick(sources:)
        sources.each do |source|
          next unless source.enabled
          next unless @registry.registered?(source.type)

          registration = @registry.fetch(source.type)
          next unless registration.pull

          state = @runtime_states.find(source.id)
          next if state&.attention_code

          @queue.enqueue(
            kind: "fetch_source",
            arguments: {"source_id" => source.id},
            available_at: state&.next_run_at || @clock.now,
            unique_key: "fetch_source:#{source.id}"
          )
        end
        @last_tick_at = @clock.now
      end

      def record_success(source:, completed_at:)
        interval = source.schedule.fetch("interval_seconds")
        jitter_bound = (interval * JITTER_PERCENT).floor
        jitter = @random.rand(-jitter_bound..jitter_bound)
        next_run_at = [completed_at + interval + jitter, completed_at].max
        @runtime_states.record_success(
          source_id: source.id,
          completed_at: completed_at,
          next_run_at: next_run_at
        )
        next_run_at
      end
    end
  end
end
