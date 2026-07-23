# frozen_string_literal: true

require "time"

module InfoDash
  module Diagnostics
    class InvalidRequest < StandardError; end
    class NotFound < StandardError; end

    # Service applies authorization before querying diagnostics and owns public
    # serialization/pagination. Routes remain transport-only and repositories
    # never need to know reader versus administrator visibility.
    class Service
      DEFAULT_LIMIT = 20
      MAX_LIMIT = 100

      def initialize(policy:, runtime_states:, attempts:, worker_pool:, scheduler:, queue:, clock: Clock.new)
        @policy = policy
        @runtime_states = runtime_states
        @attempts = attempts
        @worker_pool = worker_pool
        @scheduler = scheduler
        @queue = queue
        @clock = clock
      end

      def source_status(context:, profile_id:, source_id:)
        authorize_reader!(context, profile_id, source_id)
        state = @runtime_states.find(source_id)
        {
          source_id: source_id,
          last_success_at: timestamp(state&.last_success_at),
          last_attempt_at: timestamp(state&.last_attempt_at),
          next_run_at: timestamp(state&.next_run_at),
          consecutive_failures: state&.consecutive_failures || 0,
          attention_code: state&.attention_code
        }
      end

      def attempt_list(context:, profile_id:, source_id:, limit: nil, cursor: nil)
        authorize_reader!(context, profile_id, source_id)
        page_limit = normalize_limit(limit)
        boundary = decode_cursor(cursor)
        records = @attempts.list(
          source_id: source_id,
          limit: page_limit + 1,
          before_started_at: boundary&.fetch(:started_at),
          before_id: boundary&.fetch(:id)
        )
        page = records.first(page_limit)
        {
          items: page.map { |record| attempt_summary(record) },
          next_cursor: (encode_cursor(page.last) if records.length > page_limit)
        }
      end

      def attempt_detail(context:, profile_id:, source_id:, attempt_id:)
        administrator = context.capabilities.include?("admin")
        if administrator
          @policy.authorize!(context, capability: "admin")
        else
          authorize_reader!(context, profile_id, source_id)
        end
        record = @attempts.find_for_source(id: attempt_id, source_id: source_id)
        raise NotFound, "attempt not found" unless record

        attempt_summary(record).merge(
          correlation_id: record.correlation_id,
          classification: record.classification,
          error_message: record.error_message,
          http_status: record.http_status,
          bytes_received: record.bytes_received,
          items_processed: record.items_processed,
          completed_at: timestamp(record.completed_at),
          stages: serialize_stages(record.stages, administrator: administrator)
        )
      end

      def admin_runtime(context:)
        @policy.authorize!(context, capability: "admin")
        {
          worker_count: @worker_pool.worker_count,
          active_workers: @worker_pool.active_count,
          scheduler_last_tick_at: timestamp(@scheduler.last_tick_at),
          queued_jobs: @queue.queued_count,
          leased_jobs: @queue.leased_count,
          observed_at: timestamp(@clock.now)
        }
      end

      private

      def authorize_reader!(context, profile_id, source_id)
        @policy.authorize!(
          context,
          capability: "read",
          profile_id: profile_id,
          source_id: source_id
        )
      end

      def normalize_limit(value)
        return DEFAULT_LIMIT if value.nil? || value.to_s.empty?

        limit = Integer(value, 10)
        raise InvalidRequest, "limit must be between 1 and #{MAX_LIMIT}" unless (1..MAX_LIMIT).cover?(limit)

        limit
      rescue ArgumentError, TypeError
        raise InvalidRequest, "limit must be between 1 and #{MAX_LIMIT}"
      end

      def decode_cursor(value)
        return if value.nil? || value.empty?

        data = JSON.parse(base64_decode(value), symbolize_names: true)
        {started_at: Time.iso8601(data.fetch(:started_at)), id: Integer(data.fetch(:id))}
      rescue ArgumentError, JSON::ParserError, KeyError, TypeError
        raise InvalidRequest, "cursor is invalid"
      end

      def encode_cursor(record)
        return unless record

        base64_encode(JSON.generate(started_at: record.started_at.iso8601(6), id: record.id))
      end

      def attempt_summary(record)
        {
          id: record.id,
          outcome: record.outcome,
          error_code: record.error_code,
          duration_ms: record.duration_ms,
          started_at: timestamp(record.started_at)
        }
      end

      def serialize_stages(stages, administrator:)
        visible = administrator ? stages : stages.select(&:reader_safe)
        visible.map do |stage|
          {
            position: stage.position,
            name: stage.name,
            metadata: stage.metadata,
            recorded_at: timestamp(stage.recorded_at)
          }
        end
      end

      def timestamp(value)
        value&.utc&.iso8601(3)
      end

      # Ruby 4 no longer installs the base64 default gem. Pack's strict Base64
      # directive provides the same bytes without another production dependency.
      def base64_encode(value)
        [value].pack("m0").tr("+/", "-_").delete("=")
      end

      def base64_decode(value)
        standard = value.tr("-_", "+/")
        standard += "=" * ((4 - standard.length % 4) % 4)
        standard.unpack1("m0")
      end
    end
  end
end
