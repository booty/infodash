# frozen_string_literal: true

module InfoDash
  module Repositories
    SourceRuntimeRecord = Data.define(
      :source_id,
      :last_success_at,
      :last_attempt_at,
      :next_run_at,
      :consecutive_failures,
      :attention_code,
      :created_at,
      :updated_at
    )

    # Runtime state is persisted separately from authoritative source settings.
    # Restarts therefore retain retry/attention history without mutating YAML.
    class SourceRuntimeRepository
      def initialize(database, clock: Clock.new)
        @states = database[:source_runtime_states]
        @clock = clock
      end

      def find(source_id)
        build(@states.where(source_id: source_id).first)
      end

      def record_success(source_id:, completed_at:, next_run_at:)
        now = @clock.now.utc
        upsert(
          source_id,
          last_success_at: completed_at.utc,
          last_attempt_at: completed_at.utc,
          next_run_at: next_run_at.utc,
          consecutive_failures: 0,
          attention_code: nil,
          updated_at: now
        )
        find(source_id)
      end

      def record_failure(source_id:, attempted_at:, next_run_at:, attention_code: nil)
        now = @clock.now.utc
        existing = find(source_id)
        upsert(
          source_id,
          last_attempt_at: attempted_at.utc,
          next_run_at: next_run_at&.utc,
          consecutive_failures: (existing&.consecutive_failures || 0) + 1,
          attention_code: attention_code,
          updated_at: now
        )
        find(source_id)
      end

      private

      def upsert(source_id, attributes)
        @states.insert_conflict(target: :source_id, update: attributes).insert(
          attributes.merge(source_id: source_id, created_at: @clock.now.utc)
        )
      end

      def build(row)
        return unless row

        SourceRuntimeRecord.new(
          source_id: row.fetch(:source_id),
          last_success_at: row[:last_success_at]&.utc,
          last_attempt_at: row[:last_attempt_at]&.utc,
          next_run_at: row[:next_run_at]&.utc,
          consecutive_failures: row.fetch(:consecutive_failures),
          attention_code: row[:attention_code],
          created_at: row.fetch(:created_at).utc,
          updated_at: row.fetch(:updated_at).utc
        ).freeze
      end
    end
  end
end
