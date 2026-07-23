# frozen_string_literal: true

require "spec_helper"
require "yaml"

# Focus on semantic rules JSON Schema cannot express: cross-file secrets,
# cross-record references, duplicates, and token entropy.
RSpec.describe InfoDash::Config::Validator do
  subject(:validator) { described_class.new }

  def yaml_fixture(name)
    YAML.safe_load_file(fixture("config/#{name}"), aliases: false)
  end

  it "accepts the valid document" do
    errors = validator.call(
      yaml_fixture("valid.yml"),
      secrets: yaml_fixture("valid-secrets.yml")
    )

    expect(errors).to be_empty
  end

  it "sorts aggregated errors by path and code" do
    errors = validator.call(
      yaml_fixture("invalid.yml"),
      secrets: yaml_fixture("valid-secrets.yml")
    )

    expect(errors).to eq(errors.sort_by { |error| [error.fetch(:path), error.fetch(:code)] })
    expect(errors.map { |error| error.fetch(:path) }).to include(
      "/backup/interval_seconds",
      "/backup/keep",
      "/tokens/0/capabilities",
      "/tokens/0/profiles/0"
    )
  end
end
