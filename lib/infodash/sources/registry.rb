# frozen_string_literal: true

module InfoDash
  module Sources
    class UnknownSourceType < StandardError; end

    Registration = Data.define(
      :type,
      :pull,
      :adapter,
      :repository,
      :snapshot_builder,
      :retention
    )

    # Source families register explicitly at boot. Filesystem discovery was
    # rejected because load order and incomplete registrations should fail
    # visibly rather than varying between development and production.
    class Registry
      def initialize
        @registrations = {}
      end

      def register(type, pull:, adapter:, repository:, snapshot_builder:, retention:)
        raise ArgumentError, "duplicate source type: #{type}" if @registrations.key?(type)

        @registrations[type] = Registration.new(
          type: type,
          pull: pull,
          adapter: adapter,
          repository: repository,
          snapshot_builder: snapshot_builder,
          retention: retention
        ).freeze
      end

      def fetch(type)
        @registrations.fetch(type) { raise UnknownSourceType, type }
      end

      def registered?(type)
        @registrations.key?(type)
      end
    end
  end
end
