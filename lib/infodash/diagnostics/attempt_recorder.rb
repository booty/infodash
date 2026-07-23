# frozen_string_literal: true

module InfoDash
  module Diagnostics
    Failure = Data.define(:classification, :code, :message, :http_status)

    class DefaultClassifier
      def call(_error)
        Failure.new(
          classification: "unexpected",
          code: "unexpected_error",
          message: "Unexpected provider error",
          http_status: nil
        )
      end
    end

    # Writer exposes only approved diagnostic operations to a source handler. It
    # cannot write arbitrary attempt columns or bypass pre-persistence redaction.
    class AttemptWriter
      attr_reader :outcome, :http_status, :bytes_received, :items_processed

      def initialize(id:, repository:, redactor:, clock:)
        @id = id
        @repository = repository
        @redactor = redactor
        @clock = clock
        @outcome = "success"
      end

      def stage(name, metadata:, reader_safe: false)
        @repository.add_stage(
          attempt_id: @id,
          name: name,
          metadata: @redactor.stage_metadata(metadata),
          reader_safe: reader_safe,
          recorded_at: @clock.now
        )
      end

      def not_modified!(http_status:, bytes_received:, items_processed:)
        @outcome = "not_modified"
        @http_status = http_status
        @bytes_received = bytes_received
        @items_processed = items_processed
      end
    end

    # The recorder guarantees a terminal durable outcome around every handler
    # attempt, then re-raises failures so worker retry policy remains authoritative.
    class AttemptRecorder
      def initialize(repository:, clock: Clock.new, redactor: Redactor.new, classifier: DefaultClassifier.new)
        @repository = repository
        @clock = clock
        @redactor = redactor
        @classifier = classifier
      end

      def record(source_id:, correlation_id:)
        started_at = @clock.now
        id = @repository.start(source_id: source_id, correlation_id: correlation_id, started_at: started_at)
        writer = AttemptWriter.new(id: id, repository: @repository, redactor: @redactor, clock: @clock)
        result = yield writer
        completed_at = @clock.now
        @repository.finish(
          id: id,
          outcome: writer.outcome,
          completed_at: completed_at,
          duration_ms: duration_ms(started_at, completed_at),
          http_status: writer.http_status,
          bytes_received: writer.bytes_received,
          items_processed: writer.items_processed
        )
        result
      rescue => error
        completed_at = @clock.now
        failure = @classifier.call(error)
        if id
          @repository.finish(
            id: id,
            outcome: "failure",
            completed_at: completed_at,
            duration_ms: duration_ms(started_at, completed_at),
            classification: failure.classification,
            error_code: failure.code,
            error_message: @redactor.sanitize_message(failure.message),
            http_status: failure.http_status
          )
        end
        raise
      end

      private

      def duration_ms(started_at, completed_at)
        ((completed_at - started_at) * 1_000).round
      end
    end
  end
end
