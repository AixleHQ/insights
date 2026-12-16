# frozen_string_literal: true

module Billing
  # Single source of truth for whether a model is "premium" (expensive tier). Aixle Insights has no
  # tier flag at ingest, so tier is DERIVED from the canonical model string here, and nowhere
  # else. Premium: Anthropic opus, any -max/thinking variant, and the OpenAI o-series (o1/o3).
  # Everything else (including unknown models) is Standard, so nothing is over-counted.
  class PremiumModelClassifier
    # Substring matches on the canonical model key; any match makes the model premium.
    PREMIUM_MARKERS = [
      "opus",
      "-max",
      "max-thinking",
      "thinking"
    ].freeze

    # OpenAI reasoning series matched as whole tokens so "gpt-4o" / "gpt-4o-mini" (standard)
    # are not swept in by a bare "o1"/"o3" substring.
    PREMIUM_OSERIES = /\bo[13](?:-|\b)/

    def self.premium?(raw_model)
      return false if raw_model.blank?

      key = CanonicalModelResolver.resolve(raw_model)
      return false if key.blank?

      PREMIUM_MARKERS.any? { |marker| key.include?(marker) } || key.match?(PREMIUM_OSERIES)
    end
  end
end
