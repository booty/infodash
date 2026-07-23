# frozen_string_literal: true

module InfoDash
  module Jobs
    RetryDecision = Data.define(:retry_at, :attention_code)

    # Full jitter spreads retries from multiple sources after a shared outage.
    # Fixed or deterministic exponential delays were rejected because they create
    # synchronized retry spikes against providers and SQLite workers.
    class RetryPolicy
      BASE_DELAY = 5
      MAX_DELAY = 3_600
      MAX_RETRY_AFTER = 86_400

      def initialize(random: Random.new)
        @random = random
      end

      def for_transient(failures:, now:, retry_after: nil)
        provider_time = valid_retry_after(retry_after, now)
        delay = [BASE_DELAY * (2**(failures - 1)), MAX_DELAY].min
        RetryDecision.new(
          retry_at: provider_time || now + @random.rand(0..delay),
          attention_code: nil
        )
      end

      def for_permanent(code:)
        RetryDecision.new(retry_at: nil, attention_code: code)
      end

      private

      def valid_retry_after(retry_after, now)
        retry_after if retry_after && retry_after > now && retry_after <= now + MAX_RETRY_AFTER
      end
    end
  end
end
