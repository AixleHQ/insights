# frozen_string_literal: true

module Scm
  # Loads the stored metadata of commit events already written for a batch of shas, so a re-sync
  # of the 30-day window can keep what earlier runs measured instead of replacing it:
  #   - line stats (additions / deletions / changed_files) are carried over and the provider's
  #     per-commit stats endpoint is not called again for them, so the per-repo budget is spent only
  #     on commits that have no stats yet (AIX-781 edge case: re-sync keeps measured stats);
  #   - PR correlation fields written by MetadataEnrichers::PrCorrelator are carried over too,
  #     because ToolEvents::ConnectorUpsert replaces metadata as a whole.
  class ExistingCommitMetadata
    LINE_KEYS = %w[additions deletions changed_files].freeze
    CARRIED_KEYS = %w[pr_number pr_url pr_state].freeze

    # @return [Hash{String=>Hash}] sha -> stored metadata (string keys)
    def self.call(organization_id:, tool_name:, shas:)
      shas = shas.compact.map(&:to_s).uniq
      return {} if shas.empty?

      event_id_by_sha = ConnectorEventDedup.where(
        organization_id: organization_id, tool_name: tool_name.to_s, event_type: "commit",
        unique_key: "sha", unique_value: shas
      ).pluck(:unique_value, :tool_event_id).to_h
      return {} if event_id_by_sha.empty?

      metadata_by_id = ToolEvent.where(id: event_id_by_sha.values).pluck(:id, :metadata).to_h
      event_id_by_sha.each_with_object({}) do |(sha, event_id), result|
        metadata = metadata_by_id[event_id]
        result[sha] = metadata.to_h.stringify_keys if metadata
      end
    end

    # Line stats already measured for this commit, or nil when it has none (never measured, or
    # stored as lines_partial).
    def self.measured_line_stats(existing)
      return nil if existing.nil? || !existing.key?("additions") || existing["lines_partial"]

      LINE_KEYS.to_h { |key| [ key.to_sym, existing[key] ] }
    end

    # Fields from the stored row that a fresh sync payload does not carry and must not drop.
    def self.carried_fields(existing)
      return {} if existing.nil?

      existing.slice(*CARRIED_KEYS).compact.transform_keys(&:to_sym)
    end
  end
end
