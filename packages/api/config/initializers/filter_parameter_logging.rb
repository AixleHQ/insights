# Be sure to restart your server when you modify this file.

# Configure parameters to be partially matched (e.g. passw matches password) and filtered from the log file.
# Use this to limit dissemination of sensitive information.
# See the ActiveSupport::ParameterFilter documentation for supported notations and behaviors.
Rails.application.config.filter_parameters += [
  :passw, :email, :secret, :token, :_key, :crypt, :salt, :certificate, :otp, :ssn, :cvv, :cvc,
  :access_token, :code, :api_key, "x-api-key", :keycloak_sub, :client_secret, :api_token
]

# Conversation content (FLOW-fix): keys whose value IS a prompt, a reply or a raw payload.
# Rails logs a JSON request body as `Parameters:` and these filters match key names, not
# values, so the content keys are named here. The OTLP envelopes hide a whole OTLP body
# (an uncompressed /otel or partner body would otherwise log every attribute value, prompts
# included). Matching is by substring, so the names are specific: `prompt_id` and
# `prompt_length` stay visible. Rollbar reads this list for request reports and names the
# same keys in scrub_fields (config/initializers/rollbar.rb) for the others.
CONTENT_PARAMETER_KEYS = %w[
  resourceLogs resourceSpans resourceMetrics
  prompt_text assistant_text user_text
  raw_payload sanitized_payload
].freeze

Rails.application.config.filter_parameters += CONTENT_PARAMETER_KEYS
