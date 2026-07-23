# frozen_string_literal: true

module InfoDash
  class API < Roda
    require_relative "api/request_context"
    require_relative "api/error_renderer"
    require_relative "api/routes/health"

    plugin :json

    def self.build(token_verifier:, policy:, readiness:)
      configured = Class.new(self)
      configured.opts[:dependencies] = {
        token_verifier: token_verifier,
        policy: policy,
        readiness: readiness
      }.freeze
      configured.freeze.app
    end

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

      request.on do
        response.status = 404
        {error: {code: "not_found", message: "Route not found"}}
      end
    rescue => error
      status, body = ErrorRenderer.call(error)
      response.status = status
      body
    end
  end
end
