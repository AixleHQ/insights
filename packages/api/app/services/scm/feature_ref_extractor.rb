# frozen_string_literal: true

module Scm
  # Extracts ALL ticket references (e.g. "AIX-781") from source-control event metadata —
  # commit messages and PR/MR titles. Unlike MetadataEnrichers::JiraTicketExtractor (first-match,
  # ingest-time single ticket), this returns every distinct ref so a commit/PR touching several
  # tickets contributes to each. Pure function: no DB access, no input mutation.
  #
  # Reuses JiraTicketExtractor.pattern as the single source of truth for the ref shape and its
  # ReDoS timeout guard. Hybrid filtering (AIX-781):
  #   - allowed_keys present (connector-linked project keys) → keep only those prefixes
  #   - otherwise → generic match minus NOISE_PREFIXES (UTF-8, SHA-1, …) to cut false positives
  class FeatureRefExtractor
    # SCM metadata fields that may carry a ticket ref, in scan order.
    SCAN_KEYS = %w[message pr_title].freeze

    # Same ref shape as MetadataEnrichers::JiraTicketExtractor::DEFAULT_PATTERN (that one is
    # first-match/ingest; this one is multi-match/read). Kept in sync deliberately — a ref is a
    # ref regardless of where it's parsed.
    REF_PATTERN = /\b[A-Z][A-Z0-9]*-\d+\b/i
    # Bounds backtracking against client-controlled strings (same guard rationale as AIX-261).
    REGEXP_TIMEOUT = 0.1

    # Common hyphen-number tokens that look like refs but never are. Compared on the
    # alphabetic prefix (upcased) when no connector project keys constrain the match.
    NOISE_PREFIXES = %w[UTF SHA HTTP ISO RFC IPV MD CVE PEP ES ECMA UTF8].to_set.freeze

    # @param metadata [Hash] a tool_event metadata hash (string or symbol keys)
    # @param allowed_keys [Array<String>, nil] connector project keys (e.g. %w[AIX]) or nil
    # @return [Array<String>] distinct, uppercased refs in first-seen order
    def self.extract(metadata, allowed_keys: nil)
      return [] unless metadata.is_a?(Hash)

      regexp = Regexp.new(REF_PATTERN.source, Regexp::IGNORECASE, timeout: REGEXP_TIMEOUT)
      allowed = normalize_allowed(allowed_keys)

      refs = []
      SCAN_KEYS.each do |key|
        value = metadata[key] || metadata[key.to_sym]
        next unless value.is_a?(String)

        scan(value, regexp).each do |ref|
          up = ref.upcase
          next unless keep?(up, allowed)

          refs << up unless refs.include?(up)
        end
      end
      refs
    end

    def self.scan(value, regexp)
      value.scan(regexp)
    rescue Regexp::TimeoutError
      []
    end

    def self.normalize_allowed(allowed_keys)
      return nil if allowed_keys.blank?

      allowed_keys.filter_map { |k| k.to_s.strip.upcase.presence }.to_set.presence
    end

    def self.keep?(ref, allowed)
      # Project key = everything before the final "-<number>"; may contain digits (e.g. AIX).
      prefix = ref[/\A(.+)-\d+\z/, 1]
      return false if prefix.nil?

      if allowed
        allowed.include?(prefix)
      else
        !NOISE_PREFIXES.include?(ref[/\A[A-Z]+/])
      end
    end

    private_class_method :scan, :normalize_allowed, :keep?
  end
end
