# frozen_string_literal: true

require "digest"
require "rack/utils"

module InfoDash
  module Auth
    # Authentication and authorization failures are distinct types so the HTTP
    # boundary can return 401 versus 403 without routes choosing status codes.
    class Unauthorized < StandardError; end
    class Forbidden < StandardError; end

    class TokenVerifier
      # Accept exactly one conventional Bearer credential. Commas and whitespace
      # reject proxy-combined duplicate headers rather than guessing which wins.
      # RFC 6750: https://www.rfc-editor.org/rfc/rfc6750
      BEARER_PATTERN = /\ABearer ([^\s,]+)\z/

      def initialize(tokens)
        @tokens = tokens
      end

      def verify_authorization(header)
        match = BEARER_PATTERN.match(header.to_s)
        raise Unauthorized, "Invalid bearer token" unless match

        verify(match[1])
      end

      # Hash before repository lookup so plaintext never crosses the persistence
      # boundary. secure_compare avoids content-dependent comparison timing after
      # confirming equal length, as required by Rack's API.
      # https://www.rubydoc.info/gems/rack/Rack/Utils.secure_compare
      def verify(raw_token)
        supplied_digest = Digest::SHA256.hexdigest(raw_token)
        record = @tokens.find_by_digest(supplied_digest)
        unless record && secure_digest?(record.digest, supplied_digest)
          raise Unauthorized, "Invalid bearer token"
        end

        # Duplicate and freeze grant arrays so a repository implementation cannot
        # mutate an identity after authentication.
        API::RequestContext.new(
          token_name: record.name,
          capabilities: record.capabilities.dup.freeze,
          profiles: record.profiles.dup.freeze
        ).freeze
      end

      private

      def secure_digest?(stored, supplied)
        stored.bytesize == supplied.bytesize && Rack::Utils.secure_compare(stored, supplied)
      end
    end
  end
end
