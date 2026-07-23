# frozen_string_literal: true

require_relative "lib/infodash"

config_path = ENV.fetch("INFODASH_CONFIG_PATH", "config/examples/config.yml")
secrets_path = ENV.fetch("INFODASH_SECRETS_PATH", "config/examples/secrets.yml")
runtime = InfoDash::Boot.call(config_path:, secrets_path:)
at_exit { runtime.shutdown }

run runtime.app
