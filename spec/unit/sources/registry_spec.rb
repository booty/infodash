# frozen_string_literal: true

require "spec_helper"

# Registration is explicit so adding a source family changes one visible boot
# list rather than relying on load-order-sensitive plugin discovery.
RSpec.describe InfoDash::Sources::Registry do
  subject(:registry) { described_class.new }

  let(:components) do
    {
      pull: true,
      adapter: Object.new,
      repository: Object.new,
      snapshot_builder: Object.new,
      retention: Object.new
    }
  end

  it "registers and fetches a complete source-family definition" do
    registration = registry.register("feed", **components)

    expect(registry.fetch("feed")).to equal(registration)
    expect(registry.registered?("feed")).to be(true)
    expect(registry.registered?("sensor")).to be(false)
    expect(registration.pull).to be(true)
    expect(registration).to be_frozen
  end

  it "rejects duplicate and unknown source types" do
    registry.register("feed", **components)

    expect { registry.register("feed", **components) }
      .to raise_error(ArgumentError, "duplicate source type: feed")
    expect { registry.fetch("sensor") }
      .to raise_error(InfoDash::Sources::UnknownSourceType, "sensor")
  end
end
