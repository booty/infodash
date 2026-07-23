# frozen_string_literal: true

require_relative "lib/infodash"

# Rack servers evaluate config.ru and expect `run` to receive an object answering
# call(env). See the Rack specification: https://github.com/rack/rack/blob/main/SPEC.rdoc
# Environment overrides support service managers; example defaults keep direct
# `puma config.ru` useful for local learning. Production must override both.
config_path = ENV.fetch("INFODASH_CONFIG_PATH", "config/examples/config.yml")
secrets_path = ENV.fetch("INFODASH_SECRETS_PATH", "config/examples/secrets.yml")
runtime = InfoDash::Boot.call(config_path:, secrets_path:)

# This file gives Rack ownership of process lifetime, so at_exit releases the
# shared pool. The CLI entry point uses ensure to provide the same guarantee.
at_exit { runtime.shutdown }

run runtime.app
