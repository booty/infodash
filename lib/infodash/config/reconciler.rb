# frozen_string_literal: true

module InfoDash
  module Config
    # Convert immutable YAML intent into the runtime metadata queried by the app.
    # YAML remains authoritative; SQLite is the reconciled active view.
    class Reconciler
      def initialize(database:, profiles:, sources:, tokens:)
        @database = database
        @profiles = profiles
        @sources = sources
        @tokens = tokens
      end

      # One outer transaction prevents routes from observing mixed old/new state.
      # Narrow repositories also transact so they remain safe when called alone.
      def call(config)
        @database.transaction do
          @profiles.upsert_all(config.profiles)
          @sources.upsert_all(config.sources)
          # Removal disables work but preserves metadata and later source history.
          # Automatic deletion would make a configuration typo destructive.
          @sources.disable_missing(config.sources.map(&:id))
          @profiles.replace_all_links(config.profile_sources)
          @tokens.replace_all(config.tokens)
        end
      end
    end
  end
end
