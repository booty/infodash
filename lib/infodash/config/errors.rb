# frozen_string_literal: true

module InfoDash
  module Config
    # Invalid carries every discoverable problem so operators can fix a file in
    # one pass. Failing on only the first field was rejected because restart-based
    # activation would make configuration iteration unnecessarily slow.
    class Invalid < StandardError
      attr_reader :errors

      def initialize(errors = [], message: nil)
        # Callers may render these structured entries to CLI or JSON; freezing
        # prevents a rescue layer from changing the result in transit.
        @errors = errors.freeze
        super(message || errors.map { |error| "#{error[:path]}: #{error[:message]}" }.join("\n"))
      end
    end
  end
end
