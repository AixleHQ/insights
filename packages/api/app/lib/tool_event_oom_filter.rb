# frozen_string_literal: true

# AIX-858 — classifies the ActiveRecord::StatementInvalid wrapping
# PG::OutOfMemory raised by the tool_events session-dedup query in
# ToolEvents::Upsert#upsert_with_lock. The CLI connector re-sends a session on
# every JSONL growth, so a single failing lookup reports thousands of times
# (6.5k+ here) and burns the Rollbar quota.
#
# The query itself is being fixed to stop the OOM at the source; this filter is
# the quota backstop — it dedups the storm into one "warning" item (still visible
# for correlation, out of the error stream) instead of thousands of errors.
#
# "warning" only for a PG::OutOfMemory cause; any other StatementInvalid (a real
# query bug, a constraint violation surfaced as invalid SQL) stays at "error".
module ToolEventOomFilter
  class << self
    # Rollbar passes the exception; the return value is the level.
    def level_for(exception)
      out_of_memory?(exception) ? "warning" : "error"
    rescue StandardError
      "error" # fail open — never let the filter break reporting
    end

    private

    def out_of_memory?(exception)
      cause = exception.cause || exception
      defined?(PG::OutOfMemory) && cause.is_a?(PG::OutOfMemory)
    end
  end
end
