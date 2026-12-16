# frozen_string_literal: true

module AixleFlow
  # Errors that mean "Insights cannot take this right now", as opposed to "this record is
  # wrong". Flow re-sends on 5xx and 429 (INSIGHTS_RESEND=true) but marks records refused in
  # partialSuccess, and chunks answered 422, as failed for good. An error of this kind must
  # therefore reach the client as 5xx, never as a rejected record (FLOW-fix).
  #
  # Matches the error or any error in its `cause` chain, so an ActiveRecord::StatementInvalid
  # wrapping PG::ConnectionBad counts. Usable in `rescue AixleFlow::TransientError`.
  module TransientError
    CLASS_NAMES = %w[
      ActiveRecord::ConnectionNotEstablished
      ActiveRecord::ConnectionTimeoutError
      ActiveRecord::QueryCanceled
      ActiveRecord::Deadlocked
      ActiveRecord::LockWaitTimeout
      ActiveRecord::SerializationFailure
      ActiveRecord::AdapterTimeout
      PG::ConnectionBad
      PG::UnableToSend
      Redis::BaseConnectionError
      RedisClient::ConnectionError
      Timeout::Error
      Errno::ECONNREFUSED
      Errno::ECONNRESET
      Errno::ETIMEDOUT
      Errno::EPIPE
      Net::OpenTimeout
      Net::ReadTimeout
    ].freeze

    MAX_CAUSE_DEPTH = 5

    def self.classes
      @classes ||= CLASS_NAMES.filter_map(&:safe_constantize)
    end

    def self.transient?(error)
      depth = 0
      while error && depth <= MAX_CAUSE_DEPTH
        return true if classes.any? { |klass| error.is_a?(klass) }

        error = error.cause
        depth += 1
      end
      false
    end

    def self.===(error)
      error.is_a?(Exception) && transient?(error)
    end
  end
end
