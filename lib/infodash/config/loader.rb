# frozen_string_literal: true

require "digest"
require "yaml"

module InfoDash
  # Typed, immutable values form the boundary between operator YAML and runtime
  # code. Passing raw Hashes onward was rejected because misspelled keys and
  # mutation would turn boot errors into runtime surprises.
  ProfileConfig = Data.define(:id, :name)
  SourceConfig = Data.define(:id, :type, :enabled, :schedule, :retention, :settings, :secret_refs)
  TokenConfig = Data.define(:name, :digest, :capabilities, :profiles)
  BackupConfig = Data.define(:directory, :keep, :interval_seconds)
  AppConfig = Data.define(
    :environment,
    :database_path,
    :bind,
    :port,
    :worker_count,
    :profiles,
    :sources,
    :profile_sources,
    :tokens,
    :backup
  )

  module Config
    class Loader
      def initialize(validator: Validator.new)
        @validator = validator
      end

      # Construct runtime values only after both documents and every cross-file
      # reference are valid.
      def load(config_path:, secrets_path:)
        document = safe_load(config_path)
        secrets = safe_load(secrets_path)
        errors = @validator.call(document, secrets:)
        raise Invalid, errors unless errors.empty?

        build_config(document, secrets)
      end

      private

      # Reject Ruby object tags and aliases: configuration needs only ordinary
      # scalar/array/hash data, not general object deserialization.
      # https://ruby-doc.org/stdlib/libdoc/psych/rdoc/Psych.html#method-c-safe_load_file
      def safe_load(path)
        YAML.safe_load_file(path, permitted_classes: [], permitted_symbols: [], aliases: false) || {}
      rescue Psych::Exception => error
        detail = error.respond_to?(:problem) ? error.problem : error.message
        raise Invalid.new(message: "Configuration must use safe YAML: #{detail}")
      end

      # Deep immutability makes restart the only activation mechanism. Hot
      # mutation was rejected to keep reconciliation deterministic.
      def build_config(document, secrets)
        AppConfig.new(
          environment: document.fetch("environment"),
          database_path: document.fetch("database_path"),
          bind: document.fetch("bind"),
          port: document.fetch("port"),
          worker_count: document.fetch("worker_count"),
          profiles: build_profiles(document),
          sources: build_sources(document),
          profile_sources: deep_freeze(document.fetch("profile_sources").map(&:dup)),
          tokens: build_tokens(document, secrets),
          backup: build_backup(document)
        ).freeze
      end

      def build_profiles(document)
        document.fetch("profiles").map do |profile|
          ProfileConfig.new(id: profile.fetch("id"), name: profile.fetch("name")).freeze
        end.freeze
      end

      def build_sources(document)
        document.fetch("sources").map do |source|
          SourceConfig.new(
            id: source.fetch("id"),
            type: source.fetch("type"),
            enabled: source.fetch("enabled"),
            schedule: deep_freeze(source.fetch("schedule").dup),
            retention: deep_freeze(source.fetch("retention").dup),
            settings: deep_freeze(source.fetch("settings").dup),
            secret_refs: source.fetch("secret_refs").map(&:dup).freeze
          ).freeze
        end.freeze
      end

      # Plaintext tokens exist only in secrets.yml and this stack frame. Runtime
      # values receive digests only. Validation requires at least 32 random bytes,
      # so an offline preimage attack does not need a password-style slow hash.
      def build_tokens(document, secrets)
        token_secrets = secrets.fetch("tokens")
        document.fetch("tokens").map do |token|
          plaintext = token_secrets.fetch(token.fetch("secret"))
          TokenConfig.new(
            name: token.fetch("name"),
            digest: Digest::SHA256.hexdigest(plaintext),
            capabilities: token.fetch("capabilities").map(&:dup).freeze,
            profiles: token.fetch("profiles").map(&:dup).freeze
          ).freeze
        end.freeze
      end

      def build_backup(document)
        backup = document.fetch("backup")
        BackupConfig.new(
          directory: backup.fetch("directory"),
          keep: backup.fetch("keep"),
          interval_seconds: backup.fetch("interval_seconds")
        ).freeze
      end

      # Freezing only AppConfig would leave nested settings mutable; recurse into
      # every collection and key.
      def deep_freeze(value)
        case value
        when Hash
          value.each do |key, nested|
            deep_freeze(key)
            deep_freeze(nested)
          end
        when Array
          value.each { |nested| deep_freeze(nested) }
        end
        value.freeze
      end
    end
  end
end
