# frozen_string_literal: true

Sequel.migration do
  change do
    create_table(:profiles) do
      String :id, primary_key: true
      String :name, null: false
      DateTime :created_at, null: false
      DateTime :updated_at, null: false
    end

    create_table(:sources) do
      String :id, primary_key: true
      String :type, null: false
      TrueClass :enabled, null: false, default: true
      String :schedule_json, text: true, null: false
      String :retention_json, text: true, null: false
      String :settings_json, text: true, null: false
      String :secret_refs_json, text: true, null: false
      DateTime :created_at, null: false
      DateTime :updated_at, null: false
    end

    create_table(:profile_sources) do
      primary_key :id
      String :profile_id, null: false
      String :source_id, null: false
      foreign_key [:profile_id], :profiles, key: :id, on_delete: :restrict
      foreign_key [:source_id], :sources, key: :id, on_delete: :restrict
      index [:profile_id, :source_id], unique: true
      index :source_id
    end

    create_table(:api_tokens) do
      String :name, primary_key: true
      String :digest, null: false, unique: true
      DateTime :created_at, null: false
      DateTime :updated_at, null: false
    end

    create_table(:token_capabilities) do
      primary_key :id
      String :token_name, null: false
      String :capability, null: false
      foreign_key [:token_name], :api_tokens, key: :name, on_delete: :cascade
      check(Sequel.lit("capability IN ('read', 'ingest', 'admin')"))
      index [:token_name, :capability], unique: true
    end

    create_table(:token_profile_grants) do
      primary_key :id
      String :token_name, null: false
      String :profile_id, null: false
      foreign_key [:token_name], :api_tokens, key: :name, on_delete: :cascade
      foreign_key [:profile_id], :profiles, key: :id, on_delete: :restrict
      index [:token_name, :profile_id], unique: true
      index :profile_id
    end
  end
end
