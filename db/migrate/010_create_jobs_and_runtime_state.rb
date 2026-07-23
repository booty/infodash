# frozen_string_literal: true

# Jobs and source scheduling state live in SQLite so a process restart cannot
# forget pending work, leases, retries, or why a source stopped running. An
# in-memory Queue was rejected because it loses all four on restart.
Sequel.migration do
  change do
    create_table(:jobs) do
      primary_key :id
      String :kind, null: false
      String :arguments_json, text: true, null: false
      String :state, null: false
      DateTime :available_at, null: false
      Integer :attempts, null: false, default: 0
      String :unique_key
      String :lease_token
      DateTime :lease_expires_at
      String :last_error_code
      DateTime :created_at, null: false
      DateTime :updated_at, null: false

      check(Sequel.lit("state IN ('queued', 'leased', 'completed')"))
      index [:state, :available_at, :id]
      # Completed rows retain history but no longer block a future recurrence.
      index :unique_key,
        unique: true,
        where: Sequel.lit("unique_key IS NOT NULL AND state IN ('queued', 'leased')")
    end

    create_table(:source_runtime_states) do
      String :source_id, primary_key: true
      DateTime :last_success_at
      DateTime :last_attempt_at
      DateTime :next_run_at
      Integer :consecutive_failures, null: false, default: 0
      String :attention_code
      DateTime :created_at, null: false
      DateTime :updated_at, null: false

      foreign_key [:source_id], :sources, key: :id, on_delete: :restrict
      index :next_run_at
    end
  end
end
