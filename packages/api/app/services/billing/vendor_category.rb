# frozen_string_literal: true

module Billing
  # Single source of truth mapping a billing line item onto a decision-useful cost
  # category, so spend can be split into fixed (Seat) vs variable (metered) axes that
  # provider name alone doesn't express.
  #
  # Axis is derived from (provider, billing_model): a Cursor *seat* is "Seat" while
  # Cursor *usage* is "IDE"; token APIs are "API"; cloud cost-of-record is "Cloud".
  class VendorCategory
    SEAT = "Seat"
    IDE = "IDE"
    API = "API"
    CLOUD = "Cloud"
    OTHER = "Other"

    # provider -> category for USAGE rows (metered spend).
    USAGE_CATEGORIES = {
      "anthropic" => API,
      "openai" => API,
      "openrouter" => API,
      "gemini" => API,
      "cursor" => IDE,
      "github_copilot" => IDE,
      "bedrock" => CLOUD
    }.freeze

    class << self
      # seat rows are always the fixed Seat category regardless of provider; cloud_cost
      # is Cloud; pool/overage and usage fall back to the per-provider metered map (a
      # Cursor committed pool and its overage are both the IDE vendor axis).
      def for(provider:, billing_model:)
        case billing_model
        when "seat" then SEAT
        when "cloud_cost" then CLOUD
        else USAGE_CATEGORIES.fetch(provider, OTHER)
        end
      end
    end
  end
end
