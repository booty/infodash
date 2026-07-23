# frozen_string_literal: true

module InfoDash
  # Runtime owns shutdown ordering: stop job threads before disconnecting the
  # database they share. Idempotency accommodates signals plus at_exit/ensure.
  class Runtime
    attr_reader :app, :config, :database, :scheduler, :worker_pool

    def initialize(app:, config:, database:, scheduler:, worker_pool:)
      @app = app
      @config = config
      @database = database
      @scheduler = scheduler
      @worker_pool = worker_pool
      @shutdown_mutex = Mutex.new
      @shutdown = false
    end

    def shutdown(grace_seconds: 10)
      @shutdown_mutex.synchronize do
        return true if @shutdown

        @shutdown = true
      end
      worker_pool.stop(grace_seconds: grace_seconds)
      database.disconnect
      true
    end

    def install_signal_handlers
      %w[INT TERM].each do |signal|
        # The trap itself never blocks. A normal Ruby thread performs joins and
        # database shutdown outside signal context.
        Signal.trap(signal) { Thread.new { shutdown } }
      end
      self
    end
  end
end
