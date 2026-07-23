# frozen_string_literal: true

module InfoDash
  class Runtime
    attr_reader :app, :config, :database

    def initialize(app:, config:, database:)
      @app = app
      @config = config
      @database = database
    end

    def shutdown
      database.disconnect
    end
  end

  module Boot
    module_function

    def call(config_path:, secrets_path:, loader: Config::Loader.new)
      config = loader.load(config_path: config_path, secrets_path: secrets_path)
      database = Database.connect(
        path: config.database_path,
        max_connections: config.worker_count + 5
      )
      Database.migrate(database)

      profiles = Repositories::ProfileRepository.new(database)
      sources = Repositories::SourceRepository.new(database)
      tokens = Repositories::TokenRepository.new(database)
      Config::Reconciler.new(database:, profiles:, sources:, tokens:).call(config)

      app = API.build(
        token_verifier: Auth::TokenVerifier.new(tokens),
        policy: Auth::Policy.new(profiles),
        readiness: readiness(database)
      )
      Runtime.new(app:, config:, database:)
    rescue
      database&.disconnect
      raise
    end

    def readiness(database)
      lambda do
        database_healthy = database.test_connection
        {"configuration" => true, "database" => database_healthy}
      rescue Sequel::Error
        {"configuration" => true, "database" => false}
      end
    end
    private_class_method :readiness
  end
end
