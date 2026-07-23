# frozen_string_literal: true

require "spec_helper"

# Handler registration is explicit and duplicate-safe so every durable job kind
# has one visible owner at boot.
RSpec.describe InfoDash::Jobs::HandlerRegistry do
  subject(:registry) { described_class.new }

  it "registers and fetches a handler" do
    handler = registry.register("probe") { |job| job.id }

    expect(registry.fetch("probe")).to equal(handler)
  end

  it "rejects duplicate and unknown job kinds" do
    registry.register("probe") { true }

    expect { registry.register("probe") { false } }
      .to raise_error(ArgumentError, "duplicate job kind: probe")
    expect { registry.fetch("missing") }
      .to raise_error(InfoDash::Jobs::UnknownJobKind, "missing")
  end
end
