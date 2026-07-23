# frozen_string_literal: true

module InfoDash
  module Jobs
    # A Job is an immutable leased snapshot. The lease token is a capability: only
    # the worker holding this exact token may complete or requeue the row.
    Job = Data.define(
      :id,
      :kind,
      :arguments,
      :state,
      :available_at,
      :attempts,
      :unique_key,
      :lease_token,
      :lease_expires_at,
      :last_error_code,
      :created_at,
      :updated_at
    )

    class LeaseLost < StandardError; end
  end
end
