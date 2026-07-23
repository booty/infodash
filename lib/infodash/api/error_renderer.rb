# frozen_string_literal: true

require "securerandom"

module InfoDash
  class API
    # Typed failures cross the domain/transport boundary. Returning ad-hoc status
    # hashes from services was rejected because it couples them to Rack and makes
    # the public error envelope inconsistent.
    class NotFound < StandardError; end
    class Conflict < StandardError; end

    class ErrorRenderer
      # Unknown errors expose only a correlation ID. Later structured logs can
      # record the same ID without returning paths, SQL, or provider details.
      def self.call(error, correlation_id: SecureRandom.uuid)
        case error
        when Auth::Unauthorized
          envelope(401, "unauthorized", error.message)
        when Auth::Forbidden
          envelope(403, "forbidden", error.message)
        when Config::Invalid
          # Config errors are already sanitized, stable validation objects. Raw
          # YAML parser exceptions are normalized by Config::Loader first.
          envelope(422, "invalid_configuration", "Configuration is invalid", details: error.errors)
        when InfoDash::Diagnostics::InvalidRequest
          envelope(422, "invalid_request", error.message)
        when Repositories::SourceTypeChanged, Conflict
          envelope(409, "conflict", error.message)
        when NotFound, InfoDash::Diagnostics::NotFound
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
