# frozen_string_literal: true

module InfoDash
  class API
    RequestContext = Data.define(:token_name, :capabilities, :profiles)
  end
end
