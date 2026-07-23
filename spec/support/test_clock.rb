# frozen_string_literal: true

# Deterministic time source shared by scheduling and lease tests. Advancing an
# injected clock proves time-based behavior without sleeping or changing Time.
class TestClock
  attr_reader :now

  def initialize(now)
    @now = now
  end

  def advance(seconds)
    @now += seconds
  end
end
