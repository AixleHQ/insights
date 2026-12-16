# frozen_string_literal: true

module Oauth
  # Raised when a provider rejects the stored credential (401/403): invalid,
  # revoked, or expired. Non-retryable (only heals on reconnect), so sync jobs
  # mark the connector in error and discard rather than retry (AIX-858).
  ConnectorAuthError = Class.new(StandardError)
end
