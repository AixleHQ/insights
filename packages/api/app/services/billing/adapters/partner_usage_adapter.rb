# frozen_string_literal: true

module Billing
  module Adapters
    # Projects Aixle Flow (ingest_channel = partner) tool_events into `usage` line items with
    # provider `aixle_flow`, grouped canonical-model x user x project x day. Flow cost is an
    # AI-usage estimate, never Billed: every item is `derived`, and
    # BillingLineItem::ESTIMATE_ONLY_PROVIDERS keeps the provider out of Accrued, the ledger and
    # the reconciliation (US 12).
    #
    # NULL tokens mean "unknown", not zero (US 16). Token columns are summed over known values
    # only, cost always counts, and the amounts that must stay out of the token ratios are
    # carried in `metadata.unknown_tokens` so SpendQuery can subtract them:
    #   rate_excluded_cost_usd / rate_excluded_tokens   rows without tokens_in, tokens_out or cost
    #   cache_excluded_input_tokens                     tokens_in of rows with cache_read NULL
    #   cache_excluded_cache_read_tokens                cache_read of rows with tokens_in NULL
    #   premium_excluded_cost_usd                       cost of rows with tokens_in or tokens_out NULL
    class PartnerUsageAdapter
      PROVIDER = "aixle_flow"

      # metadata.aixle_flow_cost_basis -> cost_by_basis key. `priced` is an Insights estimate.
      BASIS_KEYS = { "reported" => "reported", "priced" => "estimated", "credits" => "credit_based" }.freeze
      BASIS_ORDER = %w[reported estimated credit_based unknown].freeze

      RATE_EXCLUDED = "(tokens_in IS NULL OR tokens_out IS NULL OR cost_usd IS NULL)"
      PREMIUM_EXCLUDED = "(tokens_in IS NULL OR tokens_out IS NULL)"
      ANY_UNKNOWN = "(tokens_in IS NULL OR tokens_out IS NULL OR cost_usd IS NULL OR cache_read_tokens IS NULL)"
      # The agents' own records relayed by Flow (raw OTLP) include prompts, tool calls and other
      # events without usage. They are activity, not usage: kept out of the projection so they
      # never count as "unknown tokens" nor make a model-less line item. Flow-made records are
      # always usage.
      USAGE_ROWS = "(metadata->>'aixle_flow_ingest_format' IS DISTINCT FROM 'raw_otlp' " \
                   "OR tokens_in IS NOT NULL OR tokens_out IS NOT NULL OR cost_usd IS NOT NULL)"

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
          .where(ingest_channel: "partner")
          .where(USAGE_ROWS)
          .where(occurred_at: start_date.beginning_of_day..end_date.end_of_day)
          .group("model", "user_id", "project_id", "DATE(occurred_at)")
          .select(
            "model", "user_id", "project_id", "DATE(occurred_at) AS day",
            "SUM(COALESCE(cost_usd, 0)) AS cost_usd",
            "SUM(tokens_in) AS tokens_in",
            "SUM(tokens_out) AS tokens_out",
            "SUM(cache_read_tokens) AS cache_read_tokens",
            "SUM(cache_write_tokens) AS cache_write_tokens",
            "SUM(COALESCE(cost_usd, 0)) FILTER (WHERE #{RATE_EXCLUDED}) AS rate_excluded_cost_usd",
            "SUM(COALESCE(tokens_in, 0) + COALESCE(tokens_out, 0)) FILTER (WHERE #{RATE_EXCLUDED}) AS rate_excluded_tokens",
            "SUM(COALESCE(tokens_in, 0)) FILTER (WHERE cache_read_tokens IS NULL) AS cache_excluded_input_tokens",
            "SUM(COALESCE(cache_read_tokens, 0)) FILTER (WHERE tokens_in IS NULL) AS cache_excluded_cache_read_tokens",
            "SUM(COALESCE(cost_usd, 0)) FILTER (WHERE #{PREMIUM_EXCLUDED}) AS premium_excluded_cost_usd",
            "COUNT(*) FILTER (WHERE #{ANY_UNKNOWN}) AS unknown_events",
            *BASIS_ORDER.map { |basis| "SUM(COALESCE(cost_usd, 0)) FILTER (WHERE #{basis_case} = '#{basis}') AS basis_#{basis}" }
          )
      end

      def basis_case
        whens = BASIS_KEYS.map { |raw, key| "WHEN '#{raw}' THEN '#{key}'" }.join(" ")
        "(CASE metadata->>'aixle_flow_cost_basis' #{whens} ELSE 'unknown' END)"
      end

      # Collapse raw-model groups onto the canonical model key so date-suffixed variants of one
      # model on one user+project+day sum into one line item (idempotency key).
      def aggregate(rows)
        rows.each_with_object({}) do |row, acc|
          key = [ CanonicalModelResolver.resolve(row.model), row.user_id, row.project_id, row.day.to_date ]
          agg = acc[key] ||= new_aggregate
          add(agg, row)
        end
      end

      def new_aggregate
        {
          cost_usd: 0.0, tokens_in: 0, tokens_out: 0, cache_read_tokens: 0, cache_write_tokens: 0,
          unknown: { "rate_excluded_cost_usd" => 0.0, "rate_excluded_tokens" => 0,
                     "cache_excluded_input_tokens" => 0, "cache_excluded_cache_read_tokens" => 0,
                     "premium_excluded_cost_usd" => 0.0, "events" => 0 },
          by_basis: BASIS_ORDER.index_with { 0.0 }
        }
      end

      def add(agg, row)
        agg[:cost_usd] += row.cost_usd.to_f
        %i[tokens_in tokens_out cache_read_tokens cache_write_tokens].each { |col| agg[col] += row[col].to_i }
        unknown = agg[:unknown]
        unknown["rate_excluded_cost_usd"] += row.rate_excluded_cost_usd.to_f
        unknown["rate_excluded_tokens"] += row.rate_excluded_tokens.to_i
        unknown["cache_excluded_input_tokens"] += row.cache_excluded_input_tokens.to_i
        unknown["cache_excluded_cache_read_tokens"] += row.cache_excluded_cache_read_tokens.to_i
        unknown["premium_excluded_cost_usd"] += row.premium_excluded_cost_usd.to_f
        unknown["events"] += row.unknown_events.to_i
        BASIS_ORDER.each { |basis| agg[:by_basis][basis] += row["basis_#{basis}"].to_f }
      end

      def build_line_item(key, agg)
        model, user_id, project_id, day = key

        {
          organization_id: organization.id,
          organization_connector_id: nil,
          user_id: user_id,
          project_id: project_id,
          provider: PROVIDER,
          billing_model: "usage",
          period_grain: "day",
          period_start: day,
          period_end: day,
          model: model,
          subproduct: nil,
          cost_usd: agg[:cost_usd],
          cost_source: "derived",
          estimated_cost_usd: agg[:cost_usd],
          tokens_in: agg[:tokens_in],
          tokens_out: agg[:tokens_out],
          cache_read_tokens: agg[:cache_read_tokens],
          cache_write_tokens: agg[:cache_write_tokens],
          token_breakdown: token_breakdown(agg),
          metadata: metadata(agg, user_id)
        }
      end

      # Same typed breakdown as UsageAdapter#token_breakdown (known tokens only).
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

      def metadata(agg, user_id)
        metadata = { "source" => PROVIDER, "cost_by_basis" => agg[:by_basis].transform_values { |v| v.round(6) } }
        metadata["unknown_tokens"] = agg[:unknown] if agg[:unknown]["events"].positive?
        # Every Flow row without a person is Untracked (never pooled): PRD Attribution.
        metadata["attribution"] = "untracked" if user_id.nil?
        metadata
      end
    end
  end
end
