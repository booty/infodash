# frozen_string_literal: true

module InfoDash
  module Repositories
    module JSONCodec
      module_function

      def dump(value)
        JSON.generate(canonical(value))
      end

      def load(value)
        deep_freeze(JSON.parse(value))
      end

      def canonical(value)
        case value
        when Hash
          value.keys.sort.to_h { |key| [key, canonical(value.fetch(key))] }
        when Array
          value.map { |item| canonical(item) }
        else
          value
        end
      end

      def deep_freeze(value)
        case value
        when Hash
          value.each do |key, item|
            key.freeze
            deep_freeze(item)
          end
        when Array
          value.each { |item| deep_freeze(item) }
        end
        value.freeze
      end
    end
  end
end
