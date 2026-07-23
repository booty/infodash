# frozen_string_literal: true

require "spec_helper"

# Exact times make retry behavior reviewable and prevent tests from depending on
# real randomness or wall-clock sleeps.
RSpec.describe InfoDash::Jobs::RetryPolicy do
  let(:time) { Time.utc(2026, 7, 22, 12) }

  it "uses full-jitter exponential backoff capped at one hour" do
    policy = described_class.new(random: TestRandom.new(40, 3_600))

    expect(policy.for_transient(failures: 5, now: time).retry_at).to eq(time + 40)
    expect(policy.for_transient(failures: 20, now: time).retry_at).to eq(time + 3_600)
  end

  it "prefers only a valid future Retry-After instant" do
    policy = described_class.new(random: TestRandom.new(10, 20))

    valid = policy.for_transient(failures: 2, now: time, retry_after: time + 300)
    past = policy.for_transient(failures: 2, now: time, retry_after: time - 1)
    too_far = policy.for_transient(failures: 3, now: time, retry_after: time + 86_401)

    expect(valid.retry_at).to eq(time + 300)
    expect(past.retry_at).to eq(time + 10)
    expect(too_far.retry_at).to eq(time + 20)
  end

  it "marks permanent failures for operator attention without retrying" do
    decision = described_class.new.for_permanent(code: "invalid_credentials")

    expect(decision.retry_at).to be_nil
    expect(decision.attention_code).to eq("invalid_credentials")
  end
end
