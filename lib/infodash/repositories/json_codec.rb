# frozen_string_literal: true

module InfoDash
  module Repositories
    # SQLite stores flexible source settings as JSON text. This codec centralizes
    # deterministic serialization and immutable reads so repositories cannot
    # disagree about JSON behavior. A schemaless document database was rejected;
    # source settings are the flexible edge of an otherwise relational model.
    module JSONCodec
      module_function

      def dump(value)
        JSON.generate(canonical(value))
      end

      def load(value)
        deep_freeze(JSON.parse(value))
      end

      # Sorted object keys produce stable bytes for tests, diagnostics, and future
      # cache/version calculations. JSON object semantics do not depend on order.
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

      # JSON.parse returns mutable containers; freeze them before records leave
      # the repository boundary.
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
