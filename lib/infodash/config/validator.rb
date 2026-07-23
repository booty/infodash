# frozen_string_literal: true

require "json_schemer"

module InfoDash
  module Config
    # JSON Schema owns shape; Ruby owns relationships across config and secrets.
    # Encoding cross-document rules as custom schema extensions was rejected as
    # less readable and harder to report precisely.
    # https://github.com/davishmcclurg/json_schemer
    class Validator
      SCHEMA_PATH = File.expand_path("../../../config/schema.json", __dir__)

      def initialize(schema: JSONSchemer.schema(Pathname(SCHEMA_PATH)))
        @schema = schema
      end

      # Sort for stable CLI output regardless of discovery order.
      def call(document, secrets:)
        errors = schema_errors(document)
        errors.concat(reference_errors(document, secrets))
        errors.concat(duplicate_errors(document))
        errors.sort_by { |error| [error.fetch(:path), error.fetch(:code)] }
      end

      private

      def schema_errors(document)
        @schema.validate(document).map do |error|
          {
            path: error.fetch("data_pointer"),
            code: error.fetch("type"),
            message: error.fetch("error")
          }
        end
      end

      # Sets keep repeated identity checks linear while JSON-pointer paths tell an
      # operator exactly which link or grant is invalid.
      def reference_errors(document, secrets)
        profiles = Array(document["profiles"]).filter_map { |profile| profile["id"] }.to_set
        sources = Array(document["sources"]).filter_map { |source| source["id"] }.to_set
        token_secrets = secrets.fetch("tokens", {})
        provider_secrets = secrets.fetch("providers", {})
        errors = []

        Array(document["profile_sources"]).each_with_index do |link, index|
          add_unknown(errors, "/profile_sources/#{index}/profile", link["profile"], profiles)
          add_unknown(errors, "/profile_sources/#{index}/source", link["source"], sources)
        end

        Array(document["tokens"]).each_with_index do |token, index|
          secret_name = token["secret"]
          unless token_secrets.key?(secret_name)
            errors << error("/tokens/#{index}/secret", "unknown_secret", "references an unknown token secret")
          end
          Array(token["profiles"]).each_with_index do |profile_id, profile_index|
            add_unknown(errors, "/tokens/#{index}/profiles/#{profile_index}", profile_id, profiles)
          end
        end

        Array(document["sources"]).each_with_index do |source, index|
          Array(source["secret_refs"]).each_with_index do |secret_name, secret_index|
            next if provider_secrets.key?(secret_name)

            errors << error(
              "/sources/#{index}/secret_refs/#{secret_index}",
              "unknown_secret",
              "references an unknown provider secret"
            )
          end
        end

        errors.concat(token_length_errors(document, token_secrets))
        errors
      end

      def duplicate_errors(document)
        errors = []
        errors.concat(duplicates(Array(document["profiles"]), "id", "/profiles"))
        errors.concat(duplicates(Array(document["sources"]), "id", "/sources"))
        errors.concat(duplicates(Array(document["tokens"]), "name", "/tokens"))
        errors.concat(duplicate_links(Array(document["profile_sources"])))
        errors
      end

      def duplicates(records, key, base_path)
        seen = Set.new
        records.each_with_index.filter_map do |record, index|
          value = record[key]
          next if value.nil? || seen.add?(value)

          error("#{base_path}/#{index}/#{key}", "duplicate", "duplicates #{key} #{value.inspect}")
        end
      end

      def duplicate_links(links)
        seen = Set.new
        links.each_with_index.filter_map do |link, index|
          value = [link["profile"], link["source"]]
          next if value.any?(&:nil?) || seen.add?(value)

          error("/profile_sources/#{index}", "duplicate", "duplicates a profile/source link")
        end
      end

      # Measure bytes, not characters: entropy must not vary with text encoding.
      def token_length_errors(document, token_secrets)
        Array(document["tokens"]).each_with_index.filter_map do |token, index|
          value = token_secrets[token["secret"]]
          next unless value.is_a?(String) && value.bytesize < 32

          error("/tokens/#{index}/secret", "secret_too_short", "must contain at least 32 bytes")
        end
      end

      def add_unknown(errors, path, value, known)
        return if value.nil? || known.include?(value)

        errors << error(path, "unknown_reference", "references unknown id #{value.inspect}")
      end

      def error(path, code, message)
        {path:, code:, message:}.freeze
      end
    end
  end
end
