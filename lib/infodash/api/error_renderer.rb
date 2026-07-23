# frozen_string_literal: true

require "securerandom"

module InfoDash
  class API
    class NotFound < StandardError; end
    class Conflict < StandardError; end

    class ErrorRenderer
      def self.call(error, correlation_id: SecureRandom.uuid)
        case error
        when Auth::Unauthorized
          envelope(401, "unauthorized", error.message)
        when Auth::Forbidden
          envelope(403, "forbidden", error.message)
        when Config::Invalid
          envelope(422, "invalid_configuration", "Configuration is invalid", details: error.errors)
        when Repositories::SourceTypeChanged, Conflict
          envelope(409, "conflict", error.message)
        when NotFound
          envelope(404, "not_found", "Resource not found")
        else
          envelope(
            500,
            "internal_error",
            "Internal server error",
            correlation_id: correlation_id
          )
        end
      end

      def self.envelope(status, code, message, **metadata)
        [status, {error: {code: code, message: message}.merge(metadata)}]
      end
      private_class_method :envelope
    end
  end
end
