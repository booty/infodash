# frozen_string_literal: true

require "optparse"
require "puma"
require "puma/configuration"
require "puma/launcher"
require_relative "../infodash"

module InfoDash
  module CLI
    USAGE = <<~TEXT
      Usage: bin/infodash COMMAND [--config PATH] [--secrets PATH]

      Commands:
        server
        config validate
        db migrate
    TEXT
    DEFAULT_CONFIG_PATH = "config/config.yml"
    DEFAULT_SECRETS_PATH = "config/secrets.yml"

    module_function

    def run(
      arguments,
      output: $stdout,
      error: $stderr,
      server: method(:run_server),
      config_validator: method(:validate_configuration),
      database_migrator: method(:migrate_database)
    )
      command, options = parse(arguments)

      case command
      when ["server"]
        server.call(**options)
      when ["config", "validate"]
        config_validator.call(**options)
        output.puts "configuration valid"
      when ["db", "migrate"]
        version = database_migrator.call(**options)
        output.puts "schema version #{version}"
      else
        error.puts USAGE
        return 64
      end
      0
    rescue OptionParser::ParseError => parse_error
      error.puts parse_error.message
      error.puts USAGE
      64
    rescue Config::Invalid => invalid
      print_validation_errors(invalid, error)
      78
    end

    def parse(arguments)
      remaining = arguments.dup
      command_length = (remaining.first == "server") ? 1 : 2
      command = remaining.shift(command_length)
      options = {
        config_path: DEFAULT_CONFIG_PATH,
        secrets_path: DEFAULT_SECRETS_PATH
      }
      OptionParser.new do |parser|
        parser.on("--config PATH") { |path| options[:config_path] = path }
        parser.on("--secrets PATH") { |path| options[:secrets_path] = path }
      end.parse!(remaining)
      raise OptionParser::InvalidOption, remaining.join(" ") unless remaining.empty?

      [command, options]
    end
    private_class_method :parse

    def validate_configuration(config_path:, secrets_path:)
      Config::Loader.new.load(config_path:, secrets_path:)
    end

    def migrate_database(config_path:, secrets_path:)
      config = Config::Loader.new.load(config_path:, secrets_path:)
      database = Database.connect(
        path: config.database_path,
        max_connections: config.worker_count + 5
      )
      Database.migrate(database)
      database[:schema_info].get(:version)
    ensure
      database&.disconnect
    end

    def run_server(config_path:, secrets_path:)
      runtime = Boot.call(config_path:, secrets_path:)
      configuration = Puma::Configuration.new do |user_config|
        user_config.app runtime.app
        user_config.bind "tcp://#{runtime.config.bind}:#{runtime.config.port}"
      end
      Puma::Launcher.new(configuration).run
    ensure
      runtime&.shutdown
    end

    def print_validation_errors(invalid, error)
      if invalid.errors.empty?
        error.puts invalid.message
      else
        invalid.errors.each do |entry|
          error.puts "#{entry[:path]} [#{entry[:code]}] #{entry[:message]}"
        end
      end
    end
    private_class_method :print_validation_errors
  end
end
