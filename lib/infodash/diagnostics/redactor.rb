# frozen_string_literal: true

require "uri"

module InfoDash
  module Diagnostics
    # Redaction happens before persistence. Rendering-time filtering alone was
    # rejected because backups and administrator APIs would still contain secrets.
    class Redactor
      REDACTED = "[REDACTED]"
      SENSITIVE_KEY = /authorization|token|secret|password|cookie|api[-_]?key/i
      SENSITIVE_QUERY_KEY = /token|secret|password|signature|api[-_]?key/i
      STAGE_KEYS = %w[
        url status content_type bytes item_count validator_present duration_ms
      ].freeze

      def call(value)
        case value
        when Hash
          value.to_h do |key, nested|
            [key, sensitive_key?(key) ? REDACTED : call(nested)]
          end
        when Array
          value.map { |nested| call(nested) }
        when String
          sanitize_url(value)
        else
          value
        end
      end

      def stage_metadata(metadata)
        allowed = metadata.select { |key, _value| STAGE_KEYS.include?(key.to_s) }
        Repositories::JSONCodec.deep_freeze(call(allowed))
      end

      def sanitize_message(message)
        message.to_s
          .gsub(%r{https?://[^\s]+}) { |url| sanitize_url(url) }
          .gsub(/Bearer\s+[^\s]+/i, "Bearer #{REDACTED}")
      end

      private

      def sensitive_key?(key)
        SENSITIVE_KEY.match?(key.to_s)
      end

      def sanitize_url(value)
        uri = URI.parse(value)
        return value unless uri.is_a?(URI::HTTP) && uri.query

        pairs = URI.decode_www_form(uri.query).map do |key, item|
          [key, SENSITIVE_QUERY_KEY.match?(key) ? REDACTED : item]
        end
        uri.query = URI.encode_www_form(pairs)
        uri.to_s
      rescue URI::InvalidURIError, ArgumentError
        value
      end
    end
  end
end
