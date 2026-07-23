# frozen_string_literal: true

module InfoDash
  class API
    module Routes
      # This route owns HTTP concerns only. Component probes are injected so the
      # route does not open database connections or know boot internals.
      module Health
        module_function

        def readiness(response:, authorization:, dependencies:)
          # Readiness reveals installation-wide state and therefore requires
          # admin even on a trusted LAN. Liveness remains the minimal public probe.
          context = dependencies.fetch(:token_verifier).verify_authorization(authorization)
          dependencies.fetch(:policy).authorize!(context, capability: "admin")
          components = dependencies.fetch(:readiness).call
          ready = components.values.all?
          # 503 tells supervisors and proxies not to send work while retaining a
          # structured diagnostic response for an authenticated operator.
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
