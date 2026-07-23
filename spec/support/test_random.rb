# frozen_string_literal: true

# Deterministic replacement for Random that also verifies callers request a
# range containing the supplied value. This catches incorrect jitter bounds.
class TestRandom
  def initialize(*values)
    @values = values
  end

  def rand(range)
    value = @values.shift
    raise "no deterministic random value remaining" unless value
    raise "#{value.inspect} is outside #{range.inspect}" unless range.include?(value)

    value
  end
end
