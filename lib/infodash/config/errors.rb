# frozen_string_literal: true

module InfoDash
  module Config
    class Invalid < StandardError
      attr_reader :errors

      def initialize(errors = [], message: nil)
        @errors = errors.freeze
        super(message || errors.map { |error| "#{error[:path]}: #{error[:message]}" }.join("\n"))
      end
    end
  end
end
