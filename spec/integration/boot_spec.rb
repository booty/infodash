# frozen_string_literal: true

require "spec_helper"
require "tmpdir"

# Cover the full composition root with a real temporary database and Rack app.
# Narrow unit tests cannot prove migration, reconciliation, and injection align.
RSpec.describe InfoDash::Boot, type: :integration do
  it "loads, migrates, reconciles, and composes a runnable application" do
    Dir.mktmpdir("infodash-boot") do |directory|
      config = InfoDash::Config::Loader.new.load(
        config_path: fixture("config/valid.yml"),
        secrets_path: fixture("config/valid-secrets.yml")
      ).with(database_path: File.join(directory, "infodash.sqlite3"))
      # Inject a validated config only to redirect the database into this owned
      # temp directory; loader parsing itself has dedicated tests.
      loader = instance_double(InfoDash::Config::Loader, load: config)

      runtime = described_class.call(
        config_path: "config.yml",
        secrets_path: "secrets.yml",
        loader: loader,
        install_signal_handlers: false
      )
      request = Rack::MockRequest.new(runtime.app)

      expect(runtime.config).to eq(config)
      expect(runtime.database.tables).to include(:profiles, :sources, :api_tokens)
      expect(runtime.database[:profiles].where(id: "home")).to be_any
      expect(runtime.worker_pool.worker_count).to eq(3)
      expect(request.get("/health/live").status).to eq(200)

      response = request.get(
        "/v1/health/ready",
        "HTTP_AUTHORIZATION" => "Bearer #{"a" * 64}"
      )
      expect(response.status).to eq(200)
      expect(JSON.parse(response.body).fetch("components")).to eq(
        "configuration" => "ok",
        "database" => "ok",
        "scheduler" => "ok",
        "workers" => "ok",
        "queue_claim" => "ok"
      )
    ensure
      runtime&.shutdown
      expect(runtime.database.pool.size).to eq(0) if runtime
    end
  end
end
