# frozen_string_literal: true

module InfoDash
  module Repositories
    # Repository return values are immutable snapshots, not live ORM models.
    # This prevents route code from issuing surprise SQL or mutating persistence.
    ProfileRecord = Data.define(:id, :name, :created_at, :updated_at)

    # Profiles and their source visibility links share one repository because the
    # authorization policy needs one narrow linked? predicate, not raw datasets.
    class ProfileRepository
      def initialize(database, clock: -> { Time.now.utc })
        @database = database
        @profiles = database[:profiles]
        @links = database[:profile_sources]
        @clock = clock
      end

      # Stable text IDs come from YAML. SQLite's conflict update preserves the
      # original creation timestamp while applying operator-controlled names.
      # https://sequel.jeremyevans.net/rdoc/files/doc/dataset_basics_rdoc.html
      def upsert_all(profiles)
        now = current_time
        @database.transaction do
          profiles.each do |profile|
            @profiles.insert_conflict(
              target: :id,
              update: {name: profile.name, updated_at: now}
            ).insert(id: profile.id, name: profile.name, created_at: now, updated_at: now)
          end
        end
      end

      def find(id)
        build(@profiles.where(id: id).first)
      end

      def all
        @profiles.order(:id).all.map { |row| build(row) }.freeze
      end

      # Links are the complete desired set, so replace them transactionally.
      # Diffing individual rows would add complexity without preserving user data.
      def replace_all_links(links)
        @database.transaction do
          @links.delete
          links.each do |link|
            @links.insert(profile_id: link.fetch("profile"), source_id: link.fetch("source"))
          end
        end
      end

      # Expose a boolean authorization fact rather than the dataset itself; SQL
      # remains confined to repositories.
      def linked?(profile_id:, source_id:)
        @links.where(profile_id: profile_id, source_id: source_id).any?
      end

      private

      def build(row)
        return unless row

        ProfileRecord.new(
          id: row.fetch(:id),
          name: row.fetch(:name),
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
