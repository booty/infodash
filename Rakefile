# frozen_string_literal: true

require "rspec/core/rake_task"

Dir[File.expand_path("lib/tasks/**/*.rake", __dir__)].sort.each { |file| load file }

RSpec::Core::RakeTask.new(:spec)
task default: :spec

desc "Run Standard Ruby"
task :lint do
  sh "bundle exec standardrb"
end
