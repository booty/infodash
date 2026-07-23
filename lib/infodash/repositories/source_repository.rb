# frozen_string_literal: true

module InfoDash
  module Repositories
    # SourceRecord separates persisted identity/control metadata from the
    # source-family content tables introduced by later plans.
    SourceRecord = Data.define(
      :id,
      :type,
      :enabled,
      :schedule,
      :retention,
      :settings,
      :secret_refs,
      :created_at,
      :updated_at
    )

    # A stable source ID cannot silently switch adapters: feed and sensor data have
    # different semantics and tables. Operators must choose a new ID instead.
    class SourceTypeChanged < StandardError; end

    class SourceRepository
      def initialize(database, clock: -> { Time.now.utc })
        @database = database
        @sources = database[:sources]
        @clock = clock
      end

      # Upsert mutable settings but guard immutable type before writing anything.
      # The outer reconciler transaction rolls back other config changes too.
      def upsert_all(sources)
        now = current_time
        @database.transaction do
          sources.each do |source|
            existing = @sources.where(id: source.id).first
            if existing && existing.fetch(:type) != source.type
              raise SourceTypeChanged, "source #{source.id.inspect} cannot change type"
            end

            attributes = serialized_attributes(source)
            @sources.insert_conflict(
              target: :id,
              update: attributes.merge(updated_at: now)
            ).insert(attributes.merge(id: source.id, created_at: now, updated_at: now))
          end
        end
      end

      def find(id)
        build(@sources.where(id: id).first)
      end

      def all
        @sources.order(:id).all.map { |row| build(row) }.freeze
      end

      # Configuration removal is reversible. Preserve the row rather than cascade
      # deleting collected data; an explicit purge command will own destruction.
      def disable_missing(ids)
        dataset = ids.empty? ? @sources : @sources.exclude(id: ids)
        dataset.update(enabled: false, updated_at: current_time)
      end

      private

      # Flexible family-specific structures remain JSON, while common identity,
      # enablement, and timestamps stay relational and indexable.
      def serialized_attributes(source)
        {
          type: source.type,
          enabled: source.enabled,
          schedule_json: JSONCodec.dump(source.schedule),
          retention_json: JSONCodec.dump(source.retention),
          settings_json: JSONCodec.dump(source.settings),
          secret_refs_json: JSONCodec.dump(source.secret_refs)
        }
      end

      def build(row)
        return unless row

        SourceRecord.new(
          id: row.fetch(:id),
          type: row.fetch(:type),
          enabled: row.fetch(:enabled),
          schedule: JSONCodec.load(row.fetch(:schedule_json)),
          retention: JSONCodec.load(row.fetch(:retention_json)),
          settings: JSONCodec.load(row.fetch(:settings_json)),
          secret_refs: JSONCodec.load(row.fetch(:secret_refs_json)),
          created_at: row.fetch(:created_at).utc,
          updated_at: row.fetch(:updated_at).utc
        ).freeze
      end

      def current_time
        @clock.call.utc
      end
    end
  end
end
