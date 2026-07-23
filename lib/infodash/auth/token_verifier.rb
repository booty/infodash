# frozen_string_literal: true

require "digest"
require "rack/utils"

module InfoDash
  module Auth
    class Unauthorized < StandardError; end
    class Forbidden < StandardError; end

    class TokenVerifier
      BEARER_PATTERN = /\ABearer ([^\s,]+)\z/

      def initialize(tokens)
        @tokens = tokens
      end

      def verify_authorization(header)
        match = BEARER_PATTERN.match(header.to_s)
        raise Unauthorized, "Invalid bearer token" unless match

        verify(match[1])
      end

      def verify(raw_token)
        supplied_digest = Digest::SHA256.hexdigest(raw_token)
        record = @tokens.find_by_digest(supplied_digest)
        unless record && secure_digest?(record.digest, supplied_digest)
          raise Unauthorized, "Invalid bearer token"
        end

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
