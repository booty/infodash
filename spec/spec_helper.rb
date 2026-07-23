# frozen_string_literal: true

require "json"
require "rack/test"
require "rspec"
require "stringio"

# Load the app as bin/infodash does, while Rack::Test calls the Rack interface in
# memory. This preserves status/header/body semantics without a TCP server.
# https://github.com/rack/rack-test
$LOAD_PATH.unshift File.expand_path("../lib", __dir__)
require "infodash"

Dir[File.expand_path("support/**/*.rb", __dir__)].sort.each { |file| require file }

module RequestHelpers
  include Rack::Test::Methods

  # Rack::Test asks examples for `app`; specialized request specs can override
  # this default with an injected API without mutating global process state.
  def app
    InfoDash::API.app
  end

  def json
    JSON.parse(last_response.body)
  end
end

module FixtureHelpers
  def fixture(relative_path)
    File.expand_path("fixtures/#{relative_path}", __dir__)
  end
end

RSpec.configure do |config|
  config.include RequestHelpers, type: :request
  config.include FixtureHelpers
  config.include DatabaseHelpers, type: :integration
  config.include ThreadHelpers
  # Random ordering finds state leaks. A fixed printed seed keeps failures
  # reproducible rather than accepting nondeterministic tests.
  config.order = :random
  config.seed = 12_345
  Kernel.srand config.seed
end
