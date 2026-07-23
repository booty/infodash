# frozen_string_literal: true

module InfoDash
  class API
    # Carry only authenticated identity and grants—not the bearer token or its
    # digest—so downstream routes cannot accidentally log credentials. Data is a
    # small immutable-value fit; a mutable session object would imply state that
    # this bearer-token API does not have.
    RequestContext = Data.define(:token_name, :capabilities, :profiles)
  end
end
