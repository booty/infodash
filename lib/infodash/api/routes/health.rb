# frozen_string_literal: true

module InfoDash
  class API
    module Routes
      module Health
        module_function

        def readiness(response:, authorization:, dependencies:)
          context = dependencies.fetch(:token_verifier).verify_authorization(authorization)
          dependencies.fetch(:policy).authorize!(context, capability: "admin")
          components = dependencies.fetch(:readiness).call
          ready = components.values.all?
          response.status = ready ? 200 : 503

          {
            status: ready ? "ready" : "not_ready",
            components: components.transform_values { |healthy| healthy ? "ok" : "unavailable" }
          }
        end
      end
    end
  end
end
