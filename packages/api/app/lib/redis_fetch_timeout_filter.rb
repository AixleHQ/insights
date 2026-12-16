# frozen_string_literal: true

# AIX-858 — classifies the RedisClient::ReadTimeoutError that Sidekiq's blocking
# fetch (BRPOP in BasicFetch#retrieve_work) raises when an idle poll outlasts the
# client's read timeout: a transient Redis hiccup / failover, not lost work — the
# worker just reconnects and keeps polling.
#
# "ignore" only when the backtrace is the fetch loop; a ReadTimeoutError raised from
# inside a job (real Redis call that timed out mid-work) still reports at error.
module RedisFetchTimeoutFilter
  FETCH_FRAME = %r{sidekiq/fetch\.rb|BasicFetch#retrieve_work}

  class << self
    # Rollbar passes the exception; the return value is the level ("ignore" drops it).
    def level_for(exception)
      return "error" unless from_fetch_loop?(exception)

      "ignore"
    rescue StandardError
      "error" # fail open — never let the filter break reporting
    end

    private

    def from_fetch_loop?(exception)
      Array(exception.backtrace).any? { |frame| frame.match?(FETCH_FRAME) }
    end
  end
end
