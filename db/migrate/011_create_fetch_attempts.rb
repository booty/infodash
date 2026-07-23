# frozen_string_literal: true

# Fetch diagnostics are durable product data, not log lines. The schema stores
# structured summaries and allowlisted stage metadata; there is deliberately no
# raw response/body/header column that could retain private provider content.
Sequel.migration do
  change do
    create_table(:fetch_attempts) do
      primary_key :id
      String :source_id, null: false
      String :correlation_id, null: false
      String :outcome, null: false
      String :classification
      String :error_code
      String :error_message, text: true
      Integer :http_status
      Integer :duration_ms
      Integer :bytes_received
      Integer :items_processed
      DateTime :started_at, null: false
      DateTime :completed_at
      DateTime :created_at, null: false
      DateTime :updated_at, null: false

      foreign_key [:source_id], :sources, key: :id, on_delete: :restrict
      check(Sequel.lit("outcome IN ('running', 'success', 'not_modified', 'failure')"))
      index [:source_id, :started_at, :id]
      index :correlation_id
    end

    create_table(:fetch_attempt_stages) do
      primary_key :id
      foreign_key :attempt_id, :fetch_attempts, null: false, on_delete: :cascade
      Integer :position, null: false
      String :name, null: false
      String :metadata_json, text: true, null: false
      TrueClass :reader_safe, null: false, default: false
      DateTime :recorded_at, null: false

      index [:attempt_id, :position], unique: true
    end
  end
end
