# frozen_string_literal: true

module Billing
  module Adapters
    # Projects usage-based spend from timeseries.tool_events into `usage` line items,
    # grouped provider x canonical-model x day. Reads raw tool_events (not the CAGG) so
    # per-day figures stay authoritative.
    #
    # cost_source: providers returning real billed money (OpenRouter, OpenAI) are `billed`;
    # token-only providers (Anthropic, Gemini, Bedrock) are `derived` via ModelPricingService;
    # Kiro is credit-priced at ingest (interim included-credit rate) and always `derived`.
    class UsageAdapter
      # tool_events.tool_name -> canonical provider. Only AI-usage tools map here;
      # source-control / PM tools are not billing sources.
      PROVIDER_BY_TOOL_NAME = {
        "anthropic_api" => "anthropic",
        "openai_api" => "openai",
        "openrouter_api" => "openrouter",
        "gemini_api" => "gemini",
        "github_copilot" => "github_copilot",
        "bedrock_api" => "bedrock",
        "kiro" => "kiro"
      }.freeze

      # Coding tools that report tokens but are not billing sources. Used only by the token
      # breakdown (Stats::TokensByProviderQuery); billing iterates PROVIDER_BY_TOOL_NAME only,
      # so these never produce line items.
      USAGE_ONLY_PROVIDER_BY_TOOL_NAME = {
        "claude_code" => "claude_code",
        "cursor" => "cursor",
        "windsurf" => "windsurf",
        "aider" => "aider",
        "continue" => "continue",
        "cody" => "cody",
        "tabnine" => "tabnine",
        "amazon_q" => "amazon_q",
        "codex" => "codex",
        "gemini_cli" => "gemini_cli"
      }.freeze

      # One provider key per AI tool: the billing keys plus the usage-only coding tools.
      TOKEN_PROVIDER_BY_TOOL_NAME = PROVIDER_BY_TOOL_NAME.merge(USAGE_ONLY_PROVIDER_BY_TOOL_NAME).freeze

      # Source-control / PM tools: never AI token usage.
      NON_AI_TOOL_NAMES = %w[jira linear github gitlab bitbucket].freeze

      BILLED_PROVIDERS = %w[openrouter openai].freeze

      # Labels of the live Postgres tool_name enum (see known_tool_names).
      def self.enum_tool_names
        ToolEvent.connection.select_values(<<~SQL)
          SELECT e.enumlabel
          FROM pg_enum e
          JOIN pg_type t ON t.oid = e.enumtypid
          WHERE t.typname = 'tool_name'
        SQL
      end

      def initialize(organization:, start_date:, end_date:)
        @organization = organization
        @start_date = start_date
        @end_date = end_date
      end

      # Returns an array of attribute hashes ready for BillingLineItem upsert.
      def call
        aggregate(rows).map { |key, agg| build_line_item(key, agg) }
      end

      private

      attr_reader :organization, :start_date, :end_date

      def rows
        organization.tool_events
          .where(tool_name: known_tool_names)
          .where("ingest_channel IS DISTINCT FROM 'partner'")
          .where(occurred_at: start_date.beginning_of_day..end_date.end_of_day)
          .group("tool_name", "model", "user_id", "project_id", "DATE(occurred_at)")
          .select(
            "tool_name",
            "model",
            "user_id",
            "project_id",
            "DATE(occurred_at) AS day",
            "SUM(tokens_in) AS tokens_in",
            "SUM(tokens_out) AS tokens_out",
            "SUM(cost_usd) AS cost_usd",
            "SUM(COALESCE(cache_read_tokens, 0)) AS cache_read_tokens",
            "SUM(COALESCE(cache_write_tokens, 0)) AS cache_write_tokens",
            "SUM(#{actor_hint_case}) AS actor_hint_events"
          )
      end

      # 1 when the event carried an actor signal that failed to resolve to a user (the
      # CorrelationService ladder keys), else 0. Lets an unattributed row say WHY: a hint
      # that didn't resolve is __Untracked__ (fixable via config/mapping), no hint is
      # __Pooled__ (shared/service key). identity_arn read defensively.
      def actor_hint_case
        keys = %w[email external_user_id git_author_email machine_id ip_address identity_arn]
        conditions = keys.map { |k| "COALESCE(metadata->>'#{k}', '') <> ''" }
        "CASE WHEN #{conditions.join(' OR ')} THEN 1 ELSE 0 END"
      end

      # Collapse raw-model groups onto the canonical model key so date-suffixed variants of
      # the same model on one provider+user+project+day sum into one line item instead of
      # colliding on the idempotency key. user_id/project_id preserved (usage attributes to
      # individuals/projects; seat/cloud stay org-level).
      def aggregate(rows)
        rows.each_with_object({}) do |row, acc|
          provider = PROVIDER_BY_TOOL_NAME[row.tool_name]
          next if provider.nil?

          key = [ provider, CanonicalModelResolver.resolve(row.model), row.user_id, row.project_id, row.day.to_date ]
          agg = acc[key] ||= { tokens_in: 0, tokens_out: 0, cost_usd: 0.0, cache_read_tokens: 0, cache_write_tokens: 0, actor_hint_events: 0 }
          agg[:tokens_in] += row.tokens_in.to_i
          agg[:tokens_out] += row.tokens_out.to_i
          agg[:cost_usd] += row.cost_usd.to_f
          agg[:cache_read_tokens] += row.cache_read_tokens.to_i
          agg[:cache_write_tokens] += row.cache_write_tokens.to_i
          agg[:actor_hint_events] += row.actor_hint_events.to_i
        end
      end

      # Restrict to tool_names that exist in the live Postgres enum. ToolEvent::TOOL_NAMES
      # can drift ahead of the DB enum (branch adds a value before its migration applies);
      # passing an unknown value makes Postgres reject the whole query, so the projector
      # would silently write nothing. Intersecting keeps the query valid in both directions.
      def known_tool_names
        PROVIDER_BY_TOOL_NAME.keys & enum_tool_names
      end

      def enum_tool_names
        @enum_tool_names ||= self.class.enum_tool_names
      end

      def build_line_item(key, agg)
        provider, model, user_id, project_id, day = key
        billed = BILLED_PROVIDERS.include?(provider)
        cost = agg[:cost_usd]
        breakdown = token_breakdown(agg)

        {
          organization_id: organization.id,
          organization_connector_id: nil,
          user_id: user_id,
          project_id: project_id,
          provider: provider,
          billing_model: "usage",
          period_grain: "day",
          period_start: day,
          period_end: day,
          model: model,
          subproduct: nil,
          cost_usd: cost,
          cost_source: billed ? "billed" : "derived",
          estimated_cost_usd: cost,
          tokens_in: agg[:tokens_in],
          tokens_out: agg[:tokens_out],
          cache_read_tokens: agg[:cache_read_tokens],
          cache_write_tokens: agg[:cache_write_tokens],
          token_breakdown: breakdown,
          metadata: usage_metadata(agg, user_id)
        }
      end

      # Typed token_type breakdown (AIX-719): maps carried token columns onto the five
      # PDF token_type values so allocation can split the invoice by the same type. tokens_in
      # is already cache-stripped at ingest, so it's input_uncached directly.
      #
      # 5m vs 1h cache-write isn't carried upstream (both ingest paths collapse cache_creation
      # into one column — see DATA-CLAUDE.md), so the write lands in cache_write_5m and the
      # `cache_split: "approximate"` metadata flag marks this.
      def token_breakdown(agg)
        {
          "input_uncached" => agg[:tokens_in],
          "output" => agg[:tokens_out],
          "cache_read" => agg[:cache_read_tokens],
          "cache_write_5m" => agg[:cache_write_tokens],
          "cache_write_1h" => 0,
          "other" => 0
        }
      end

      def usage_metadata(agg, user_id)
        metadata = { "source" => "tool_events" }
        metadata["cache_split"] = "approximate" if agg[:cache_write_tokens].positive?
        # Only unattributed rows carry an attribution bucket hint. A dollar with no user
        # is __Untracked__ when at least one source event had an actor hint that failed to
        # resolve, else __Pooled__ (shared/service key). Attributed rows omit the hint.
        metadata["attribution"] = agg[:actor_hint_events].positive? ? "untracked" : "pooled" if user_id.nil?
        metadata
      end
    end
  end
end
