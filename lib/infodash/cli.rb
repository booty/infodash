# frozen_string_literal: true

require "puma"
require "rack/builder"

module InfoDash
  module CLI
    USAGE = "Usage: bin/infodash server"

    module_function

    def run(arguments, error: $stderr, server: nil)
      server ||= method(:run_server)

      case arguments.first
      when "server"
        server.call
        0
      else
        error.puts USAGE
        64
      end
    end

    def run_server
      rack_app = Rack::Builder.parse_file(File.expand_path("../../config.ru", __dir__))
      configuration = Puma::Configuration.new do |user_config|
        user_config.app rack_app
        user_config.bind "tcp://127.0.0.1:9292"
      end
      Puma::Launcher.new(configuration).run
    end
  end
end
