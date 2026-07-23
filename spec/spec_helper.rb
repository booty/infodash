# frozen_string_literal: true

require "json"
require "rack/test"
require "rspec"
require "stringio"

$LOAD_PATH.unshift File.expand_path("../lib", __dir__)
require "infodash"

module RequestHelpers
  include Rack::Test::Methods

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
  config.order = :random
  config.seed = 12_345
  Kernel.srand config.seed
end
