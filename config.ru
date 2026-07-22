# frozen_string_literal: true

require_relative "lib/infodash"

run InfoDash::API.freeze.app
