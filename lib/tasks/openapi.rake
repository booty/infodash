# frozen_string_literal: true

require "json_schemer"
require "yaml"

# OpenAPI is the normative client contract. This fast task validates its required
# 3.1 structure; request specs use Committee to validate actual response bodies.
# https://spec.openapis.org/oas/v3.1.0
# https://github.com/interagent/committee
namespace :openapi do
  desc "Validate the OpenAPI baseline"
  task :validate do
    path = File.expand_path("../../openapi/openapi.yml", __dir__)
    document = YAML.safe_load_file(path, aliases: true)
    # JSONSchemer gives deterministic structural errors without a network fetch
    # of the large upstream OpenAPI meta-schema. Committee provides the deeper
    # path/response integration check in the test suite.
    baseline = JSONSchemer.schema(
      {
        "type" => "object",
        "required" => ["openapi", "info", "paths", "components"],
        "properties" => {
          "openapi" => {"const" => "3.1.0"},
          "info" => {"type" => "object"},
          "paths" => {"type" => "object", "minProperties" => 1},
          "components" => {"type" => "object"}
        }
      }
    )
    errors = baseline.validate(document).to_a
    raise "invalid OpenAPI baseline: #{errors.inspect}" unless errors.empty?

    document.dig("components", "schemas").each_value { |schema| JSONSchemer.schema(schema) }
    raise "OpenAPI baseline must define /v1/health/ready" unless document.dig("paths", "/v1/health/ready")

    puts "OpenAPI valid"
  end
end
