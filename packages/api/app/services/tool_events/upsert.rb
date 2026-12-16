# frozen_string_literal: true

module ToolEvents
  # Creates or updates a tool_event, deduplicating on session_id.
  #
  # Context: the CLI connector (@aixle/insights) re-sends a session when its JSONL
  # transcript file grows. Each re-send should UPDATE the existing record (with
  # the latest aggregated token counts) rather than create a new row. Without
  # this, the Events page accumulates duplicate rows that inflate apparent cost.
  #
  # TimescaleDB constraint: UNIQUE indexes on hypertables must include the
  # partition column (occurred_at). Since occurred_at must not change after
  # creation, we enforce uniqueness here at the application layer instead.
  # See also +ToolEvents::ConnectorUpsert+ for connector webhook dedupe by metadata keys.
  #
  # Race-condition safety: pg_advisory_xact_lock serialises concurrent requests
  # for the same session_id, eliminating the TOCTOU window in the naive
  # find-then-insert approach.
  class Upsert
    MUTABLE_FIELDS = %i[
      tokens_in tokens_out tokens_total cost_usd
      model duration_ms project_id repository_id metadata
      cache_read_tokens cache_write_tokens
    ].freeze

    # Server-stamped metadata — stripped from incoming payloads so clients
    # cannot forge it: renormalization provenance (AIX-260), PR
    # correlation results (AIX-261; a forged pr_url is a malicious link
    # rendered in the UI), and prompt text (AIX-263; event_texts is the
    # sole home for prompt text, with separate retention). jira_ticket is
    # deliberately NOT reserved — clients may supply it directly.
    RESERVED_METADATA_KEYS = %w[
      renormalized_from renormalized_by
      pr_number pr_url pr_state pr_lookup_status
      prompt_text assistant_text
      source_partner aixle_flow_deployment_id
    ].freeze

    COLUMN_MIRROR_METADATA_KEYS = %w[
      ingest_channel cost_source
      prompt_id aixle.prompt.id prompt.id
      cache_read_tokens cache_write_tokens cache_creation_tokens
    ].freeze

    # Events tagged with these cost_model values store non-real-token metrics in
    # tokens_in/tokens_out. Moving them out under semantic metadata keys prevents
    # inflation of token aggregations while preserving the raw measurements.
    #
    # +fabricated_cost+ flags models whose client cost_usd is itself derived from
    # those unreliable inputs (char/4 token estimates), so it must be nilled too —
    # otherwise the fabricated cost keeps inflating cost aggregations. Line-count
    # events keep their cost: it is a legitimate line-based estimate, not char/4.
    # Note: "derivative" (Claude tool-use children) is intentionally absent — those events
    # carry no tokens at all, so there is nothing to relocate. enrich_cost! is a no-op for them.
    ESTIMATED_METRICS_KEYS = {
      "estimated_line_count"      => { in_key: "lines_suggested",     out_key: "lines_accepted",      fabricated_cost: false },
      "estimated_transcript_text" => { in_key: "tokens_estimated_in", out_key: "tokens_estimated_out", fabricated_cost: true }
    }.freeze

    SCHEMA_VERSION = CanonicalColumns::SCHEMA_VERSION

    # AIX-858. tool_events is a TimescaleDB hypertable that compresses chunks
    # older than 7 days; the idx_tool_events_session_id expression index is NOT
    # maintained on compressed chunks. An unbounded session lookup therefore
    # decompression-scans the full history and exhausts backend memory
    # (PG::OutOfMemory). Session re-sends only ever target recent data, so we
    # bound the dedup to the uncompressed window (7 days + slack) — this keeps
    # the lookup on the live index and never touches a compressed chunk.
    DEDUP_WINDOW = 8.days

    # @return [Hash] { tool_event: ToolEvent, created: Boolean }
    def self.call(attributes)
      new(attributes).call
    end

    def initialize(attributes)
      @attributes = attributes
      @session_id = attributes.dig(:metadata, "session_id") ||
                    attributes.dig(:metadata, :session_id)
    end

    def call
      strip_reserved_metadata!
      stamp_ingest_channel!
      stamp_canonical_columns!
      promote_model_from_metadata!
      normalize_model!
      normalize_cache_inflated_tokens!
      promote_cache_tokens_from_metadata!
      enrich_cost!
      strip_column_mirror_metadata!

      if @session_id.present?
        upsert_with_lock
      else
        normalize_event_type!
        extract_jira_ticket!
        event = ToolEvent.create!(@attributes)
        enqueue_pr_correlation(event)
        { tool_event: event, created: true }
      end
    end

    private

    def normalize_model!
      @attributes[:model] = ModelStringNormalizer.normalize(@attributes[:model])
    end

    def promote_model_from_metadata!
      return if @attributes[:model].present?

      model_from_metadata = @attributes.dig(:metadata, "model") ||
                            @attributes.dig(:metadata, :model)
      return if model_from_metadata.blank?

      @attributes[:model] = model_from_metadata
    end

    # AIX-519 (regression of AIX-350): the standard ingest path trusts the
    # client's tokens_in verbatim. A stale aixle-insights CLI reports
    # tokens_in = base_input + cache_read + cache_write (Anthropic bundles all three
    # in usage.input_tokens) while still emitting the correct base_input_tokens and
    # cache breakdown in metadata. That inflates token aggregates and, because cost
    # is then priced on the bloated count, server-estimated cost too.
    #
    # base_input_tokens is authoritative when present: tokens_in must equal it.
    # We only ever correct downward (tokens_in > base) so a correctly-mapped payload
    # (tokens_in already == base) is a no-op. This is the write-time twin of the
    # BackfillCacheTokenAccuracy migration, keeping the invariant on fresh ingest.
    def normalize_cache_inflated_tokens!
      base_sym = @attributes.delete(:base_input_tokens)
      base_str = @attributes.delete("base_input_tokens")
      base = base_sym.presence || base_str.presence
      if base.blank?
        metadata = @attributes[:metadata]
        base = metadata["base_input_tokens"] || metadata[:base_input_tokens] if metadata.is_a?(Hash)
      end
      return if base.blank?

      base = Integer(base, exception: false)
      return if base.nil?

      tokens_in = @attributes[:tokens_in].to_i
      return unless tokens_in > base

      @attributes[:tokens_in] = base
      @attributes[:tokens_total] = base + @attributes[:tokens_out].to_i
    end

    def promote_cache_tokens_from_metadata!
      metadata = @attributes[:metadata]
      return unless metadata.is_a?(Hash)

      if @attributes[:cache_read_tokens].blank?
        value = metadata["cache_read_tokens"] || metadata[:cache_read_tokens]
        @attributes[:cache_read_tokens] = value.to_i if value.present?
      end

      if @attributes[:cache_write_tokens].blank?
        value = metadata["cache_write_tokens"] || metadata[:cache_write_tokens]
        @attributes[:cache_write_tokens] = value.to_i if value.present?
      end
    end

    def enrich_cost!
      return if relocate_estimated_metrics!

      cost  = @attributes[:cost_usd]
      t_in  = @attributes[:tokens_in]
      t_out = @attributes[:tokens_out]

      if (cost.nil? || cost.to_f.zero?) && (t_in.present? || t_out.present?)
        result = ModelPricingService.calculate_cost(
          tokens_in:          t_in.to_i,
          tokens_out:         t_out.to_i,
          cache_read_tokens:  @attributes[:cache_read_tokens].to_i,
          cache_write_tokens: @attributes[:cache_write_tokens].to_i,
          model:              @attributes[:model],
          tool:               @attributes[:tool_name],
          organization:       organization
        )
        @attributes[:cost_usd] = result[:total_cost]

        set_cost_source("server_estimated")
      else
        set_cost_source("client")
      end
    end

    # Relocates estimated-metric events out of the real-token columns and returns
    # true when one was handled (so +enrich_cost!+ skips re-pricing).
    #
    # These events store line counts or char/4 text estimates in tokens_in/out;
    # we move them to metadata under semantic keys so they never inflate token
    # aggregations. When the cost was also derived from those estimates
    # (+fabricated_cost+), the cost is nilled so it cannot inflate cost
    # aggregations either.
    def relocate_estimated_metrics!
      cost_model = @attributes.dig(:metadata, "cost_model") ||
                   @attributes.dig(:metadata, :cost_model)
      keys = ESTIMATED_METRICS_KEYS[cost_model]
      return false unless keys

      @attributes[:cost_source] = "client"
      @attributes[:metadata] = (@attributes[:metadata] || {}).merge(
        keys[:in_key]  => @attributes[:tokens_in],
        keys[:out_key] => @attributes[:tokens_out]
      )
      @attributes[:tokens_in]  = nil
      @attributes[:tokens_out] = nil
      @attributes[:cost_usd]   = nil if keys[:fabricated_cost]
      true
    end

    def set_cost_source(source)
      @attributes[:cost_source] = source
    end

    def strip_column_mirror_metadata!
      metadata = @attributes[:metadata]
      return unless metadata.is_a?(Hash)

      @attributes[:metadata] = metadata.except(*COLUMN_MIRROR_METADATA_KEYS, *COLUMN_MIRROR_METADATA_KEYS.map(&:to_sym))
    end

    # Clients must not be able to forge server renormalization provenance —
    # reserved keys are stripped on every path, even with the feature flag off.
    def strip_reserved_metadata!
      metadata = @attributes[:metadata]
      return unless metadata.is_a?(Hash)

      @attributes[:metadata] = metadata.except(
        *RESERVED_METADATA_KEYS,
        *RESERVED_METADATA_KEYS.map(&:to_sym)
      )
    end

    def stamp_ingest_channel!
      channel = @attributes.delete(:ingest_channel).to_s.presence
      @attributes[:ingest_channel] = ToolEvent::INGEST_CHANNELS.include?(channel) ? channel : "other"
    end

    def stamp_canonical_columns!
      @attributes[:schema_version]       = SCHEMA_VERSION
      @attributes[:aggregation_level]    = @session_id.present? ? "conversation" : "raw"
      @attributes[:principal_resolution] = resolve_principal_resolution
      @attributes[:prompt_id]            = resolve_prompt_id
    end

    def resolve_principal_resolution
      supplied = @attributes[:principal_resolution].to_s
      return supplied if ToolEvent::PRINCIPAL_RESOLUTIONS.include?(supplied)

      @attributes[:user_id].present? ? "native" : "unresolved"
    end

    def resolve_prompt_id
      metadata = @attributes[:metadata]
      candidates = [ @attributes[:prompt_id] ]
      if metadata.is_a?(Hash)
        candidates += [ metadata["prompt_id"], metadata[:prompt_id], metadata["aixle.prompt.id"], metadata["prompt.id"] ]
      end
      candidates.map { |value| value.to_s.strip.presence }.compact.first
    end

    # Re-tags generic "chat" events into finer types (commit/test/edit) from
    # metadata hints — defensive net for pre-T-02 CLIs (AIX-260). Called
    # only on the create branches: session re-sends must never flip an existing
    # row's type nor stamp renormalized_* metadata onto it (event_type is
    # intentionally NOT in MUTABLE_FIELDS, but metadata is).
    def normalize_event_type!
      return unless renormalization_enabled?

      derived = EventTypeNormalizer.derive(
        event_type: @attributes[:event_type],
        metadata:   @attributes[:metadata]
      )
      return if derived.nil? || derived == @attributes[:event_type]

      original = @attributes[:event_type]
      @attributes[:event_type] = derived
      @attributes[:metadata] = (@attributes[:metadata] || {}).merge(
        "renormalized_from" => original,
        "renormalized_by"   => "server_v1"
      )
    end

    # Stamps the Jira ticket key derived from metadata hints (AIX-261).
    # Create branches only — session re-sends must not stamp (same contract
    # as normalize_event_type!). A client-supplied value wins only when it
    # fully matches the ticket pattern; anything else is dropped before it
    # can reach the serializer (review decision D4).
    def extract_jira_ticket!
      metadata = @attributes[:metadata]
      client_value = metadata.is_a?(Hash) ? (metadata["jira_ticket"] || metadata[:jira_ticket]) : nil

      if client_value.present?
        normalized = MetadataEnrichers::JiraTicketExtractor.normalize(client_value)
        if normalized
          @attributes[:metadata] = metadata.except(:jira_ticket).merge("jira_ticket" => normalized)
          return
        end

        metadata = metadata.except("jira_ticket", :jira_ticket)
        @attributes[:metadata] = metadata
      end

      ticket = MetadataEnrichers::JiraTicketExtractor.extract(metadata)
      return if ticket.nil?

      @attributes[:metadata] = (metadata || {}).merge("jira_ticket" => ticket)
    end

    # Default ON outside production; production opts in by setting
    # DB90_EVENT_TYPE_RENORMALIZATION=true on the Rails API deployment.
    def renormalization_enabled?
      default = Rails.env.production? ? "false" : "true"
      ActiveModel::Type::Boolean.new.cast(ENV.fetch("DB90_EVENT_TYPE_RENORMALIZATION", default)) || false
    end

    # Kicks off async PR correlation for freshly created commit events
    # (AIX-261). Create-only by construction (both call sites sit on the
    # create branches); the GitHub lookup itself runs in Sidekiq, never on
    # the ingest hot path.
    def enqueue_pr_correlation(event)
      return unless pr_correlation_enabled?
      return unless @attributes[:event_type] == "commit"

      metadata = @attributes[:metadata]
      return unless metadata.is_a?(Hash)

      commit_hash = metadata["commit_hash"].presence || metadata[:commit_hash].presence ||
                    metadata["sha"].presence || metadata[:sha].presence
      return if commit_hash.blank?

      PrCorrelationJob.perform_later(event.id)
    end

    # Default ON outside production; production opts in by setting
    # DB90_PR_CORRELATION=true on the Rails API deployment.
    def pr_correlation_enabled?
      default = Rails.env.production? ? "false" : "true"
      ActiveModel::Type::Boolean.new.cast(ENV.fetch("DB90_PR_CORRELATION", default)) || false
    end

    def upsert_with_lock
      ToolEvent.transaction do
        # Advisory lock auto-released at transaction end — serialises concurrent
        # requests for the same session_id to eliminate the TOCTOU window.
        lock_key = Zlib.crc32(@session_id)
        ToolEvent.connection.execute("SELECT pg_advisory_xact_lock(#{Integer(lock_key)})")

        existing = ToolEvent
          .where(organization_id: @attributes[:organization_id])
          .where("occurred_at >= ?", DEDUP_WINDOW.ago)
          .where("metadata->>'session_id' = ?", @session_id)
          .first

        if existing
          existing.update!(mutable_attributes)
          { tool_event: existing, created: false }
        else
          normalize_event_type!
          extract_jira_ticket!
          event = ToolEvent.create!(@attributes)
          enqueue_pr_correlation(event)
          { tool_event: event, created: true }
        end
      end
    end

    def mutable_attributes
      @attributes.slice(*MUTABLE_FIELDS)
    end

    def organization
      @organization ||= Organization.find(@attributes[:organization_id])
    end
  end
end
