# frozen_string_literal: true

module InfoDash
  module Config
    class Reconciler
      def initialize(database:, profiles:, sources:, tokens:)
        @database = database
        @profiles = profiles
        @sources = sources
        @tokens = tokens
      end

      def call(config)
        @database.transaction do
          @profiles.upsert_all(config.profiles)
          @sources.upsert_all(config.sources)
          @sources.disable_missing(config.sources.map(&:id))
          @profiles.replace_all_links(config.profile_sources)
          @tokens.replace_all(config.tokens)
        end
      end
    end
  end
end
