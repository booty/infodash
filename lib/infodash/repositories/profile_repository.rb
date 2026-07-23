# frozen_string_literal: true

module InfoDash
  module Repositories
    ProfileRecord = Data.define(:id, :name, :created_at, :updated_at)

    class ProfileRepository
      def initialize(database, clock: -> { Time.now.utc })
        @database = database
        @profiles = database[:profiles]
        @links = database[:profile_sources]
        @clock = clock
      end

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

      def replace_all_links(links)
        @database.transaction do
          @links.delete
          links.each do |link|
            @links.insert(profile_id: link.fetch("profile"), source_id: link.fetch("source"))
          end
        end
      end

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
