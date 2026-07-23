# frozen_string_literal: true

module InfoDash
  # A tiny time boundary keeps scheduling code deterministic in tests without
  # monkey-patching Time or sleeping. Production receives real UTC wall time.
  class Clock
    def now
      Time.now.utc
    end
  end
end
