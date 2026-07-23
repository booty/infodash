# frozen_string_literal: true

module InfoDash
  module Repositories
    AttemptStageRecord = Data.define(:id, :position, :name, :metadata, :reader_safe, :recorded_at)
    AttemptRecord = Data.define(
      :id,
      :source_id,
      :correlation_id,
      :outcome,
      :classification,
      :error_code,
      :error_message,
      :http_status,
      :duration_ms,
      :bytes_received,
      :items_processed,
      :started_at,
      :completed_at,
      :stages
    )

    # AttemptRepository is the only SQL boundary for diagnostics. It returns
    # immutable records so API services cannot mutate or append unsafe metadata.
    class AttemptRepository
      def initialize(database, clock: Clock.new)
        @database = database
        @attempts = database[:fetch_attempts]
        @stages = database[:fetch_attempt_stages]
        @clock = clock
      end

      def start(source_id:, correlation_id:, started_at: @clock.now)
        now = @clock.now.utc
        @attempts.insert(
          source_id: source_id,
          correlation_id: correlation_id,
          outcome: "running",
          started_at: started_at.utc,
          created_at: now,
          updated_at: now
        )
      end

      def add_stage(attempt_id:, name:, metadata:, reader_safe:, recorded_at: @clock.now)
        @database.transaction do
          position = @stages.where(attempt_id: attempt_id).max(:position).to_i + 1
          @stages.insert(
            attempt_id: attempt_id,
            position: position,
            name: name,
            metadata_json: JSONCodec.dump(metadata),
            reader_safe: reader_safe,
            recorded_at: recorded_at.utc
          )
        end
      end

      def finish(id:, outcome:, completed_at:, **attributes)
        @attempts.where(id: id, outcome: "running").update(
          attributes.merge(
            outcome: outcome,
            completed_at: completed_at.utc,
            updated_at: @clock.now.utc
          )
        )
      end

      def find(id)
        build(@attempts.where(id: id).first)
      end

      def first
        build(@attempts.order(:id).first)
      end

      def find_for_source(id:, source_id:)
        build(@attempts.where(id: id, source_id: source_id).first)
      end

      def list(source_id:, limit:, before_started_at: nil, before_id: nil)
        dataset = @attempts.where(source_id: source_id)
        if before_started_at && before_id
          dataset = dataset.where(
            Sequel.|(
              Sequel[:started_at] < before_started_at,
              Sequel.&({started_at: before_started_at}, Sequel[:id] < before_id)
            )
          )
        end
        dataset.order(Sequel.desc(:started_at), Sequel.desc(:id)).limit(limit).map { |row| build(row) }.freeze
      end

      private

      def build(row)
        return unless row

        AttemptRecord.new(
          id: row.fetch(:id),
          source_id: row.fetch(:source_id),
          correlation_id: row.fetch(:correlation_id),
          outcome: row.fetch(:outcome),
          classification: row[:classification],
          error_code: row[:error_code],
          error_message: row[:error_message],
          http_status: row[:http_status],
          duration_ms: row[:duration_ms],
          bytes_received: row[:bytes_received],
          items_processed: row[:items_processed],
          started_at: row.fetch(:started_at).utc,
          completed_at: row[:completed_at]&.utc,
          stages: build_stages(row.fetch(:id))
        ).freeze
      end

      def build_stages(attempt_id)
        @stages.where(attempt_id: attempt_id).order(:position).map do |row|
          AttemptStageRecord.new(
            id: row.fetch(:id),
            position: row.fetch(:position),
            name: row.fetch(:name),
            metadata: JSONCodec.load(row.fetch(:metadata_json)),
            reader_safe: row.fetch(:reader_safe),
            recorded_at: row.fetch(:recorded_at).utc
          ).freeze
        end.freeze
      end
    end
  end
end
