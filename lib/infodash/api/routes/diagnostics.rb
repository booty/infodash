# frozen_string_literal: true

module InfoDash
  class API
    module Routes
      # Roda routing extracts path/query/header values, then delegates all
      # authorization and serialization decisions to Diagnostics::Service.
      module Diagnostics
        module_function

        def route(request:, authorization:, dependencies:)
          service = dependencies.fetch(:diagnostics)
          context = dependencies.fetch(:token_verifier).verify_authorization(authorization)

          request.get "admin", "runtime" do
            service.admin_runtime(context: context)
          end

          request.on "profiles", String, "sources", String do |profile_id, source_id|
            request.get "status" do
              service.source_status(context: context, profile_id: profile_id, source_id: source_id)
            end

            request.get "attempts", Integer do |attempt_id|
              service.attempt_detail(
                context: context,
                profile_id: profile_id,
                source_id: source_id,
                attempt_id: attempt_id
              )
            end

            request.get "attempts" do
              service.attempt_list(
                context: context,
                profile_id: profile_id,
                source_id: source_id,
                limit: request.params["limit"],
                cursor: request.params["cursor"]
              )
            end
          end
        end
      end
    end
  end
end
