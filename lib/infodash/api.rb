# frozen_string_literal: true

module InfoDash
  # Roda applications are Rack applications: Puma sends each request as a Rack
  # environment hash and receives [status, headers, body]. Roda's routing tree
  # consumes path segments as nested matchers succeed.
  # https://github.com/jeremyevans/roda
  # https://github.com/rack/rack/blob/main/SPEC.rdoc
  class API < Roda
    require_relative "api/request_context"
    require_relative "api/error_renderer"
    require_relative "api/routes/health"
    require_relative "api/routes/diagnostics"

    # Serialize returned Hash objects at the HTTP boundary. Hand-written JSON
    # middleware was rejected because Roda already supplies this focused plugin.
    # https://roda.jeremyevans.net/rdoc/files/doc/json_rdoc.html
    plugin :json

    # Give each runtime an anonymous subclass with frozen dependencies. Roda's
    # inheritable opts preserve a normal Rack app without mutable process globals
    # or a service locator that would leak state between tests.
    def self.build(token_verifier:, policy:, readiness:, diagnostics: nil)
      configured = Class.new(self)
      configured.opts[:dependencies] = {
        token_verifier: token_verifier,
        policy: policy,
        readiness: readiness,
        diagnostics: diagnostics
      }.freeze
      # Roda freezes production apps to finalize plugin state before exposing the
      # Rack callable. https://roda.jeremyevans.net/rdoc/classes/Roda.html
      configured.freeze.app
    end

    # This block runs once per request. Specific matchers precede the catch-all
    # because request.on matches any remaining path. Liveness intentionally
    # bypasses authentication so process monitors can distinguish dead from live.
    route do |request|
      request.get "health", "live" do
        {status: "ok"}
      end

      request.get "v1", "health", "ready" do
        Routes::Health.readiness(
          response: response,
          authorization: request.env["HTTP_AUTHORIZATION"],
          dependencies: self.class.opts.fetch(:dependencies)
        )
      end

      request.on "v1" do
        Routes::Diagnostics.route(
          request: request,
          authorization: request.env["HTTP_AUTHORIZATION"],
          dependencies: self.class.opts.fetch(:dependencies)
        )
      end

      request.on do
        response.status = 404
        {error: {code: "not_found", message: "Route not found"}}
      end
    # Central mapping keeps domain code independent of HTTP status codes and
    # prevents Rack's generic exception pages from leaking internal details.
    rescue => error
      status, body = ErrorRenderer.call(error)
      response.status = status
      body
    end
  end
end
