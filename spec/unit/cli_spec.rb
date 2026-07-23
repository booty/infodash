# frozen_string_literal: true

require "spec_helper"
require "infodash/cli"

# Inject command callables so exit codes and output are deterministic without
# launching Puma or mutating a configured database.
RSpec.describe InfoDash::CLI do
  # Regression: `require "puma"` alone does not define the configuration and
  # launcher classes used by the real server path.
  it "loads the Puma classes required by the real server path" do
    expect(Puma::Configuration).to be_a(Class)
    expect(Puma::Launcher).to be_a(Class)
  end

  it "returns a usage error for an unknown command" do
    error = StringIO.new

    status = described_class.run(["unknown"], error: error)

    expect(status).to eq(64)
    expect(error.string).to include("Usage: bin/infodash COMMAND")
  end

  it "dispatches the server command" do
    server = instance_double(Proc)
    allow(server).to receive(:call).with(config_path: "custom.yml", secrets_path: "private.yml")

    status = described_class.run(
      ["server", "--config", "custom.yml", "--secrets", "private.yml"],
      server: server
    )

    expect(status).to eq(0)
    expect(server).to have_received(:call).once
  end

  it "validates configuration without mutating runtime state" do
    validator = instance_double(Proc)
    allow(validator).to receive(:call).with(config_path: "custom.yml", secrets_path: "private.yml")
    output = StringIO.new

    status = described_class.run(
      ["config", "validate", "--config", "custom.yml", "--secrets", "private.yml"],
      output: output,
      config_validator: validator
    )

    expect(status).to eq(0)
    expect(output.string).to eq("configuration valid\n")
  end

  it "prints every safe validation error and exits with configuration status" do
    validator = lambda do |**|
      raise InfoDash::Config::Invalid.new([
        {path: "/worker_count", code: "minimum", message: "must be at least 1"},
        {path: "/tokens/0", code: "secret_missing", message: "secret is unavailable"}
      ])
    end
    error = StringIO.new

    status = described_class.run(
      ["config", "validate", "--config", "bad.yml", "--secrets", "private.yml"],
      error: error,
      config_validator: validator
    )

    expect(status).to eq(78)
    expect(error.string.lines).to eq([
      "/worker_count [minimum] must be at least 1\n",
      "/tokens/0 [secret_missing] secret is unavailable\n"
    ])
  end

  it "reports the migrated schema version" do
    migrator = instance_double(Proc)
    allow(migrator).to receive(:call).and_return(1)
    output = StringIO.new

    status = described_class.run(
      ["db", "migrate", "--config", "custom.yml", "--secrets", "private.yml"],
      output: output,
      database_migrator: migrator
    )

    expect(status).to eq(0)
    expect(output.string).to eq("schema version 1\n")
  end
end
