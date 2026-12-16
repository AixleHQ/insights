# frozen_string_literal: true

# AIX-858 — classifies the "uninitialized constant <JobClass>" NameError that
# Sidekiq raises at dispatch when a queued job names a worker that no longer
# exists (renamed/removed worker, or a staging reset, with jobs still in Redis).
# const_get runs before any middleware (sidekiq-8.1.0 processor.rb:146), so the
# job retries and reports each time — one orphaned cron class produced 2.7k+ here.
#
# "ignore" is returned only for this exact shape; any other NameError (including
# one for a class that still resolves) stays at error. Actual Redis cleanup is a
# separate step (rake db90:cleanup_orphaned_sidekiq_jobs); this just stops noise.
module OrphanedJobNameErrorFilter
  UNINITIALIZED_CONSTANT = /\Auninitialized constant ([A-Z]\w*(?:::[A-Z]\w*)*)/

  class << self
    # Rollbar passes the exception; the return value is the level ("ignore" drops it).
    def level_for(exception)
      return "error" unless orphaned_constant?(exception)

      "ignore"
    rescue StandardError
      "error" # fail open — never let the filter break reporting
    end

    private

    # True only for "uninitialized constant X" where X does not resolve; a real,
    # resolvable constant in the message is a genuine bug and must still report.
    def orphaned_constant?(exception)
      match = UNINITIALIZED_CONSTANT.match(exception.message.to_s)
      return false unless match

      !constant_defined?(match[1])
    end

    def constant_defined?(name)
      Object.const_get(name)
      true
    rescue NameError
      false
    end
  end
end
