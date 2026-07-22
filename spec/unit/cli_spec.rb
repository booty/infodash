# frozen_string_literal: true

require "spec_helper"
require "infodash/cli"

RSpec.describe InfoDash::CLI do
  it "returns a usage error for an unknown command" do
    error = StringIO.new

    status = described_class.run(["unknown"], error: error)

    expect(status).to eq(64)
    expect(error.string).to eq("Usage: bin/infodash server\n")
  end

  it "dispatches the server command" do
    server = instance_double(Proc)
    allow(server).to receive(:call)

    status = described_class.run(["server"], server: server)

    expect(status).to eq(0)
    expect(server).to have_received(:call).once
  end
end
