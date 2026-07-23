# frozen_string_literal: true

require "json_schemer"
require "yaml"

namespace :openapi do
  desc "Validate the OpenAPI baseline"
  task :validate do
    path = File.expand_path("../../openapi/openapi.yml", __dir__)
    document = YAML.safe_load_file(path, aliases: true)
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
