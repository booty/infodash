# frozen_string_literal: true

module InfoDash
  class API < Roda
    plugin :json

    route do |request|
      request.get "health", "live" do
        {status: "ok"}
      end

      request.on do
        response.status = 404
        {error: {code: "not_found", message: "Route not found"}}
      end
    end
  end
end
