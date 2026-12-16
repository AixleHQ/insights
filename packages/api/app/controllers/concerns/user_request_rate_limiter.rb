# frozen_string_literal: true

# Per-user request rate limit for the signed-in API (FLOW-356).
#
# One browser sending a few hundred parallel requests (2026-12-04, about 185 at once)
# held every database connection of the API and answered 500 to everyone for ten
# minutes. This check runs before authentication, keyed on the token's subject, so a
# request over the limit never reaches the database (authentication itself syncs the
# user). Ingest paths keep their own limiter (IngestRateLimiter) and skip this one.
#
# Fixed windows of WINDOW_SECONDS in Redis; fails open when the cache is unavailable.
module UserRequestRateLimiter
  extend ActiveSupport::Concern

  WINDOW_SECONDS = 10
  DEFAULT_LIMIT = 50

  def self.limit
    [ ENV.fetch("API_USER_RATE_LIMIT_PER_10S", DEFAULT_LIMIT).to_i, 1 ].max
  end

  private

  def throttle_user_requests!
    subject = request.env["jwt.claims"]&.dig("sub")
    return if subject.blank?

    now = Time.current.to_i
    window = now / WINDOW_SECONDS
    count = Rails.cache.increment("api:user_rate:#{subject}:#{window}", 1, expires_in: (WINDOW_SECONDS * 2).seconds)
    return if count.nil? || count <= UserRequestRateLimiter.limit

    retry_after = WINDOW_SECONDS - (now % WINDOW_SECONDS)
    response.set_header("Retry-After", retry_after.to_s)
    render json: { error: "Rate Limited", code: "rate_limit_exceeded", retry_after: retry_after },
           status: :too_many_requests
  end
end
