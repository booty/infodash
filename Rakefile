# frozen_string_literal: true

require "rspec/core/rake_task"

# Discover operational tasks explicitly. A framework autoloader was rejected:
# this is plain Ruby, and visible load order behaves identically on macOS and Pi.
Dir[File.expand_path("lib/tasks/**/*.rake", __dir__)].sort.each { |file| load file }

# Official integration: https://rspec.info/features/3-13/rspec-core/command-line/rake-task/
# Keeping specs as the default makes `rake` useful for both local loops and CI.
RSpec::Core::RakeTask.new(:spec)
task default: :spec

desc "Run Standard Ruby"
task :lint do
  sh "bundle exec standardrb"
end
