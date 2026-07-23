# frozen_string_literal: true

require "securerandom"

module InfoDash
  module Jobs
    # SQLite is both persistence and the arbitration point for workers. IMMEDIATE
    # transactions serialize claim/enqueue decisions before reading candidate
    # rows, avoiding the select-then-update race of an ordinary deferred transaction.
    class Queue
      ACTIVE_STATES = %w[queued leased].freeze

      def initialize(database, clock: Clock.new)
        @database = database
        @jobs = database[:jobs]
        @clock = clock
        @listeners = []
        @listeners_mutex = Mutex.new
        @claim_healthy = true
      end

      def enqueue(kind:, arguments:, available_at:, unique_key: nil)
        now = current_time
        id = @database.transaction(mode: :immediate) do
          existing = active_unique(unique_key)
          next existing.fetch(:id) if existing

          @jobs.insert(
            kind: kind,
            arguments_json: Repositories::JSONCodec.dump(arguments),
            state: "queued",
            available_at: available_at.utc,
            attempts: 0,
            unique_key: unique_key,
            created_at: now,
            updated_at: now
          )
        end
        listeners.each(&:call)
        id
      end

      # Workers subscribe to enqueue events so an idle pool wakes immediately.
      # The durable row remains the source of truth; this callback is only a hint.
      def subscribe(&listener)
        @listeners_mutex.synchronize { @listeners << listener }
        listener
      end

      def claim(now:, lease_seconds:)
        job = @database.transaction(mode: :immediate) do
          row = eligible(now.utc).order(:available_at, :id).first
          next unless row

          token = SecureRandom.hex(24)
          @jobs.where(id: row.fetch(:id)).update(
            state: "leased",
            lease_token: token,
            lease_expires_at: now.utc + lease_seconds,
            attempts: row.fetch(:attempts) + 1,
            updated_at: now.utc
          )
          build(@jobs.where(id: row.fetch(:id)).first)
        end
        @claim_healthy = true
        job
      rescue Sequel::Error
        @claim_healthy = false
        raise
      end

      def complete(id:, lease_token:)
        update_lease(
          id: id,
          lease_token: lease_token,
          values: {
            state: "completed",
            lease_token: nil,
            lease_expires_at: nil,
            updated_at: current_time
          }
        )
      end

      def retry_at(id:, lease_token:, available_at:, error_code:)
        update_lease(
          id: id,
          lease_token: lease_token,
          values: {
            state: "queued",
            available_at: available_at.utc,
            lease_token: nil,
            lease_expires_at: nil,
            last_error_code: error_code,
            updated_at: current_time
          }
        )
      end

      def release_expired(now:)
        @jobs.where(state: "leased").where { lease_expires_at < now.utc }.update(
          state: "queued",
          lease_token: nil,
          lease_expires_at: nil,
          updated_at: now.utc
        )
      end

      def leased_count
        @jobs.where(state: "leased").count
      end

      def queued_count
        @jobs.where(state: "queued").count
      end

      def claim_healthy?
        @claim_healthy
      end

      def next_available_at
        # Selecting the declared column preserves Sequel's DateTime conversion;
        # SQLite's MIN aggregate has no declared type and returns raw text.
        @jobs.where(state: "queued").order(:available_at).get(:available_at)&.utc
      end

      private

      def listeners
        @listeners_mutex.synchronize { @listeners.dup }
      end

      def active_unique(unique_key)
        return unless unique_key

        @jobs.where(unique_key: unique_key, state: ACTIVE_STATES).first
      end

      def eligible(now)
        eligible_state = Sequel.|(
          {state: "queued"},
          Sequel.&({state: "leased"}, Sequel[:lease_expires_at] < now)
        )
        @jobs.where(eligible_state).where { available_at <= now }
      end

      def update_lease(id:, lease_token:, values:)
        updated = @jobs.where(id: id, state: "leased", lease_token: lease_token).update(values)
        raise LeaseLost, "job lease is no longer current" unless updated == 1

        true
      end

      def build(row)
        Job.new(
          id: row.fetch(:id),
          kind: row.fetch(:kind),
          arguments: Repositories::JSONCodec.load(row.fetch(:arguments_json)),
          state: row.fetch(:state),
          available_at: row.fetch(:available_at).utc,
          attempts: row.fetch(:attempts),
          unique_key: row[:unique_key],
          lease_token: row[:lease_token],
          lease_expires_at: row[:lease_expires_at]&.utc,
          last_error_code: row[:last_error_code],
          created_at: row.fetch(:created_at).utc,
          updated_at: row.fetch(:updated_at).utc
        ).freeze
      end

      def current_time
        @clock.now.utc
      end
    end
  end
end
