# frozen_string_literal: true

module InfoDash
  module Repositories
    # TokenRecord intentionally exposes only a digest and grants. Plaintext exists
    # in secrets.yml/client configuration and never reaches persistence.
    TokenRecord = Data.define(:name, :digest, :capabilities, :profiles, :created_at, :updated_at)

    class TokenRepository
      def initialize(database, clock: -> { Time.now.utc })
        @database = database
        @tokens = database[:api_tokens]
        @capabilities = database[:token_capabilities]
        @grants = database[:token_profile_grants]
        @clock = clock
      end

      # Tokens are desired configuration, not user-created accounts. Replacing all
      # rows in one transaction removes revoked grants without leaving stale joins.
      # A patch API was rejected because token lifecycle is restart-controlled.
      def replace_all(tokens)
        now = current_time
        @database.transaction do
          @grants.delete
          @capabilities.delete
          @tokens.delete
          tokens.each { |token| insert(token, now) }
        end
      end

      # Digest lookup narrows candidates before TokenVerifier performs the final
      # timing-safe comparison. No method accepts or returns plaintext.
      def find_by_digest(digest)
        row = @tokens.where(digest: digest).first
        build(row)
      end

      private

      def insert(token, now)
        @tokens.insert(name: token.name, digest: token.digest, created_at: now, updated_at: now)
        token.capabilities.each do |capability|
          @capabilities.insert(token_name: token.name, capability: capability)
        end
        token.profiles.each do |profile_id|
          @grants.insert(token_name: token.name, profile_id: profile_id)
        end
      end

      def build(row)
        return unless row

        name = row.fetch(:name)
        TokenRecord.new(
          name: name,
          digest: row.fetch(:digest),
          capabilities: @capabilities.where(token_name: name).order(:capability).select_map(:capability).freeze,
          profiles: @grants.where(token_name: name).order(:profile_id).select_map(:profile_id).freeze,
          created_at: row.fetch(:created_at).utc,
          updated_at: row.fetch(:updated_at).utc
        ).freeze
      end

      def current_time
        @clock.call.utc
      end
    end
  end
end
