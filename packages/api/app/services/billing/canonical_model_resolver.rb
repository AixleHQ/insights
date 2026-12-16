# frozen_string_literal: true

module Billing
  # Collapses provider-native model strings to one canonical key so cross-provider
  # "spend by model" slices aggregate correctly. Bedrock prefixes and version/date
  # suffixes describe the same underlying model:
  #   anthropic.claude-sonnet-4-6-20250514-v1:0 -> claude-sonnet-4-6
  #   claude-3-5-sonnet-20241022                -> claude-3-5-sonnet
  #
  # Falls back to the normalized raw string when no rule matches, so an unknown model
  # is still grouped consistently (never dropped).
  class CanonicalModelResolver
    # Strips an AWS Bedrock inference-profile / region prefix (e.g. "us.", "eu.")
    # and the "<vendor>." namespace, leaving the bare model id.
    BEDROCK_PREFIX = /\A(?:[a-z]{2}\.)?(?:anthropic|amazon|meta|cohere|mistral|ai21)\./

    # Trailing provider version/date qualifiers: "-20250514", "-v1:0", "-v2:0", ":0".
    VERSION_SUFFIX = /-\d{8}(?:-v\d+(?::\d+)?)?\z|-v\d+(?::\d+)?\z|:\d+\z/

    def self.resolve(raw)
      new(raw).resolve
    end

    def initialize(raw)
      @raw = raw
    end

    def resolve
      normalized = ModelStringNormalizer.normalize(@raw)
      return nil if normalized.nil?

      key = normalized.downcase
      key = key.sub(BEDROCK_PREFIX, "")
      key = key.sub(VERSION_SUFFIX, "")
      key.presence || normalized
    end
  end
end
