# frozen_string_literal: true

module InfoDash
  module Jobs
    class UnknownJobKind < StandardError; end

    # Explicit registration makes the durable kind-to-code mapping reviewable.
    # Constant lookup or dynamic dispatch from persisted strings was rejected as
    # both unsafe and difficult to validate at boot.
    class HandlerRegistry
      def initialize
        @handlers = {}
      end

      def register(kind, &handler)
        raise ArgumentError, "handler block required" unless handler
        raise ArgumentError, "duplicate job kind: #{kind}" if @handlers.key?(kind)

        @handlers[kind] = handler
      end

      def fetch(kind)
        @handlers.fetch(kind) { raise UnknownJobKind, kind }
      end
    end
  end
end
