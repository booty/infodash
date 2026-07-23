# frozen_string_literal: true

# Coordinate concurrency tests through queues and scheduler hints instead of
# sleep. Wall-clock sleeps make fast machines waste time and slow machines flake.
module ThreadHelpers
  def two_threads(&block)
    ready = ::Queue.new
    start = ::Queue.new
    threads = 2.times.map do
      Thread.new do
        ready << true
        start.pop
        block.call
      end
    end
    2.times { ready.pop }
    2.times { start << true }
    threads.map(&:value)
  end

  def eventually(timeout: 1)
    deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + timeout
    loop do
      return yield
    rescue RSpec::Expectations::ExpectationNotMetError
      raise if Process.clock_gettime(Process::CLOCK_MONOTONIC) >= deadline

      Thread.pass
    end
  end
end
