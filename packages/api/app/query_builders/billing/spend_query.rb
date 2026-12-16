# frozen_string_literal: true

module Billing
  # Read-only aggregations over billing_line_items, scoped to an org and a period_start
  # range. Rows are already daily/cycle grain, so this reads the table directly.
  class SpendQuery
    def initialize(organization:, start_date:, end_date:, project_id: nil, provider: nil)
      @organization = organization
      # Bounds are optional (AIX-831): a nil start/end means an unbounded "All Time"
      # aggregate. #base applies the period filter only when a bound is present, so omitting
      # dates no longer silently collapses to a 30-day window.
      @start_date = start_date&.to_date
      @end_date = end_date&.to_date
      @project_id = project_id.presence
      @provider = provider.presence
    end

    # Threshold on |variance_pct| for the reconciliation status ladder.
    RECONCILIATION_WARN_PCT = 5.0
    RECONCILIATION_FAIL_PCT = 15.0

    # Billing models that are org-wide by nature (never attributed to an individual):
    # seat + committed pool + on-demand overage (all connector-level) and cloud cost-of-
    # record. Kept single-sourced so summary conservation and forecasts agree.
    ORG_LEVEL_MODELS = %w[seat pool overage cloud_cost].freeze

    # Consumption lane billed per token/unit: on-demand usage + cloud cost-of-record. This is
    # the spend directly comparable to a metered invoice (unlike fixed seats/pools).
    METERED_MODELS = %w[usage cloud_cost].freeze

    # Cycle-grain forms materialized once per billing cycle (SeatProration), added WHOLE to
    # a month-to-date figure rather than linearly extrapolated like daily usage/cloud.
    CYCLE_WHOLE_MODELS = %w[seat pool overage].freeze

    # Totals plus billed-vs-derived and per-billing-model splits.
    #
    # Conservation (both per-user and per-project views reconcile to the invoice):
    #   total == Σ(by_user)    + unattributed_cost_usd + org_level_cost_usd
    #   total == Σ(by_project) + no_project_cost_usd   + org_level_cost_usd
    # mappable_cost_usd (__Untracked__) is the unattributed slice with an actor hint, so it
    # becomes attributable once an admin maps the identity; unmapped_actor_count is the CTA
    # count behind it. Neither changes the total.
    def summary
      rows = base.group(:cost_source).pluck(:cost_source, Arel.sql("SUM(cost_usd)"))
      by_source = rows.to_h.transform_values(&:to_f)

      by_model_rows = invoice_base.group(:billing_model).pluck(:billing_model, Arel.sql("SUM(cost_usd)"))
      by_billing_model = by_model_rows.to_h.transform_values(&:to_f)
      accrued = invoice_base.where(cost_source: "derived").sum(:cost_usd).to_f
      partner = partner_usage

      org_level = base.where(billing_model: ORG_LEVEL_MODELS).sum(:cost_usd).to_f
      unattributed = base.where(billing_model: "usage", user_id: nil).sum(:cost_usd).to_f
      no_project = base.where(billing_model: "usage", project_id: nil).sum(:cost_usd).to_f
      # Metered estimate = derived (cost_source) share only, so the "tokens × rate" card never
      # folds in the billed invoice. Matches the Cost trend line (Σ derived_cost_usd).
      metered_estimate = base.where(billing_model: METERED_MODELS, cost_source: "derived").sum(:cost_usd).to_f
      premium = premium_split(base)
      cache = cache_and_econ(base)
      total = by_source.values.sum
      buckets = unattributed_by_bucket
      ledger = billing_model_ledger
      api_rates = at_api_rates(ledger)

      {
        total_cost_usd: total.round(6),
        billed_cost_usd: (by_source["billed"] || 0.0).round(6),
        derived_cost_usd: (by_source["derived"] || 0.0).round(6),
        # Metered token-rate estimate (usage + cloud_cost, derived only): the estimate lane,
        # kept distinct from billed_cost_usd and never summed with it. Equals Cost trend AI line.
        usage_cost_usd: metered_estimate.round(6),
        # Consumed-but-not-yet-invoiced accrual = the derived (estimate) lane, NOT a future-
        # invoice forecast. The contract-elapsed accrual needs the commitments model (see GAP).
        # Aixle Flow (estimate-only) cost is excluded: it is AI-usage estimate, never Accrued.
        accrued_cost_usd: accrued.round(6),
        # Aixle Flow share of usage_cost_usd, split by cost basis, and its share of
        # __Untracked__ (Flow rows with no matched person).
        partner_usage_cost_usd: partner[:cost],
        partner_cost_by_basis: partner[:by_basis],
        untracked_partner_cost_usd: partner[:untracked],
        unattributed_cost_usd: unattributed.round(6),
        no_project_cost_usd: no_project.round(6),
        org_level_cost_usd: org_level.round(6),
        coverage_ratio: coverage_ratio(total, unattributed),
        # Coverage differs by dimension: person-coverage excludes usage with no user_id;
        # project-coverage excludes usage with no project_id. The pooled ceiling (the cap any
        # rollout can reach) is derived on the client from unattributed_by_bucket.__Pooled__.
        coverage_by_person: coverage_ratio(total, unattributed),
        coverage_by_project: coverage_ratio(total, no_project),
        premium_cost_usd: premium[:premium_cost_usd],
        premium_pct: premium[:premium_pct],
        cache_hit_rate: cache[:cache_hit_rate],
        blended_cost_per_mtok: cache[:blended_cost_per_mtok],
        by_billing_model: by_billing_model.transform_values { |v| v.round(6) },
        # Per-lane invoiced (billed) vs accrued (derived estimate) — accrued is the token
        # estimate, NOT a contract-elapsed accrual (needs the commitments model).
        billing_model_ledger: ledger,
        # Reference-only: ALL tokens repriced at list model rates (never billed) — contrasted
        # with the fixed-plan invoice to show the pool-vs-API saving.
        at_api_rates_usd: api_rates[:at_api_rates_usd],
        pool_vs_api_savings_usd: api_rates[:pool_vs_api_savings_usd],
        pool_vs_overage: pool_vs_overage,
        unattributed_by_bucket: buckets,
        mappable_cost_usd: buckets["__Untracked__"],
        unmapped_actor_count: unmapped_actor_count,
        seat_waste: seat_waste,
        by_token_type: by_token_type
      }
    end

    # Token totals per token_type across usage rows (org scope), summed from the typed
    # token_breakdown jsonb map (AIX-719). Feeds Task 02 allocation and the honest
    # cache-hit denominator. Missing keys COALESCE to 0; `other` surfaces unclassified
    # tokens so they are visible (alarmable) rather than silently dropped.
    def by_token_type
      token_type_totals(base)
    end

    def user_by_token_type(user_id)
      token_type_totals(for_user(user_id))
    end

    # Per-lane invoiced-vs-accrued ledger for the Billing models table. Groups the two lanes
    # the UI shows (Metered = usage/cloud_cost, Fixed = seat/pool/overage) and splits each by
    # cost_source: billed → invoiced (a real invoice line), derived → accrued (token estimate).
    # accrued here is the consumption estimate for that lane, NOT a contract-elapsed accrual.
    LEDGER_LANES = { "metered" => METERED_MODELS, "fixed" => %w[seat pool overage] }.freeze

    def billing_model_ledger
      rows = invoice_base
        .group(:billing_model, :cost_source)
        .pluck(:billing_model, :cost_source, Arel.sql("SUM(cost_usd)"))

      LEDGER_LANES.transform_values do |models|
        lane = rows.select { |model, _, _| models.include?(model) }
        invoiced = lane.select { |_, source, _| source == "billed" }.sum { |_, _, c| c.to_f }
        accrued = lane.select { |_, source, _| source == "derived" }.sum { |_, _, c| c.to_f }
        { invoiced_usd: invoiced.round(6), accrued_usd: accrued.round(6) }
      end
    end

    # Reference-only repricing: value EVERY consumed token at list model rates, so the UI can
    # contrast "what a pure metered plan would have cost" against the fixed-plan invoice. The
    # saving is that reference minus the fixed-lane invoice (floored at 0 — a fixed plan that
    # costs more than API rates is not a "saving"). Never entered into any cost basis.
    def at_api_rates(ledger)
      rows = base
        .where(billing_model: %w[usage seat pool overage])
        .where.not(model: nil)
        .group(:model)
        .pluck(
          :model,
          Arel.sql("COALESCE(SUM((token_breakdown->>'input_uncached')::bigint), 0)"),
          Arel.sql("COALESCE(SUM((token_breakdown->>'output')::bigint), 0)"),
          Arel.sql("COALESCE(SUM((token_breakdown->>'cache_read')::bigint), 0)"),
          Arel.sql("COALESCE(SUM((token_breakdown->>'cache_write_5m')::bigint + (token_breakdown->>'cache_write_1h')::bigint), 0)")
        )

      repriced = rows.sum do |model, input, output, cache_read, cache_write|
        ModelPricingService.calculate_cost(
          tokens_in: input, tokens_out: output, model: model,
          cache_read_tokens: cache_read, cache_write_tokens: cache_write,
          organization: organization
        )[:total_cost]
      end

      fixed_invoiced = ledger.dig("fixed", :invoiced_usd) || 0.0
      savings = [ repriced - fixed_invoiced, 0.0 ].max

      { at_api_rates_usd: repriced.round(6), pool_vs_api_savings_usd: savings.round(6) }
    end

    # Committed-pool vs on-demand-overage spend (PDF §02). pool = prepaid included
    # allowance consumed over the cycle; overage = marginal $ billed post-fact above the
    # pool. Kept as a named slice so the UI can show "burning the plan we paid for" apart
    # from "paying beyond plan" without re-deriving from by_billing_model.
    def pool_vs_overage
      totals = base.where(billing_model: %w[pool overage])
        .group(:billing_model).sum(:cost_usd).transform_values { |v| v.to_f.round(6) }

      {
        pool_cost_usd: totals["pool"] || 0.0,
        overage_cost_usd: totals["overage"] || 0.0
      }
    end

    # Aggregate dead-seat waste across fixed seat/pool rows: paid seats with no activity in
    # the cycle, valued at their per-seat cost (stamped by SeatAdapter from a real
    # active_users signal). Zero when no connector exposes activity. A direct
    # cost-savings signal (PDF §03 seats: dead_seat).
    def seat_waste
      # Activity signal from connector config, not money: keep superseded connector rows.
      rows = base(include_superseded: true)
        .where(billing_model: %w[seat pool])
        .where("metadata ? 'waste_usd'")
        .pluck(Arel.sql("COALESCE((metadata->>'dead_seats')::int, 0)"),
               Arel.sql("COALESCE((metadata->>'waste_usd')::numeric, 0)"))

      {
        dead_seats: rows.sum { |dead, _| dead.to_i },
        waste_usd: rows.sum { |_, waste| waste.to_f }.round(6)
      }
    end

    # Provider/model breakdown of the unattributed usage bucket (user_id IS NULL), so
    # the UI can drill the mystery spend that by_user deliberately excludes.
    def unattributed_breakdown
      base
        .where(billing_model: "usage", user_id: nil)
        .group(:provider, :model)
        .pluck(:provider, :model, Arel.sql("SUM(cost_usd)"), Arel.sql("COUNT(*)"))
        .map do |provider, model, cost, count|
          { provider: provider, model: model, cost_usd: cost.to_f.round(6), line_item_count: count }
        end
        .sort_by { |row| -row[:cost_usd] }
    end

    # Partitions the unattributed usage total (user_id IS NULL) into named buckets so each
    # dollar's *reason* for being unattributed is visible (borrowed from the ai-ops-dash
    # taxonomy; PDF §05/§07). Sum of buckets == unattributed_cost_usd exactly.
    #
    #   __Untracked__ - a source event carried an actor hint that failed to resolve
    #                   (fixable via named keys / OTEL / tool-account mapping).
    #   __Pooled__    - no per-actor signal at all (a shared/service key). Default bucket.
    #   __Deleted__   - actor was removed. Structurally near-impossible for a NULL-user row
    #                   here: User has_many :tool_events dependent: :restrict_with_error, so
    #                   a user with events cannot be hard-deleted and removed-member events
    #                   keep their user_id (they show under by_user, not here). Kept in the
    #                   taxonomy for parity/forward-compat; stays 0 until an upstream signal
    #                   nulls the user on deletion.
    def unattributed_by_bucket
      rows = base
        .where(billing_model: "usage", user_id: nil)
        .group(Arel.sql("metadata->>'attribution'"))
        .pluck(Arel.sql("metadata->>'attribution'"), Arel.sql("SUM(cost_usd)"))

      buckets = { "__Untracked__" => 0.0, "__Pooled__" => 0.0, "__Deleted__" => 0.0 }
      rows.each do |attribution, cost|
        buckets[bucket_label(attribution)] += cost.to_f
      end
      buckets.transform_values { |v| v.round(6) }
    end

    # Per-provider reconciliation of the invoice (billed) against our own estimate.
    #
    # variance is billed vs the token-derived estimate, taken PER ROW from
    # estimated_cost_usd — not billed-bucket vs derived-bucket. A billed-only provider
    # (OpenAI /costs, OpenRouter, Cursor overage) carries its estimate on the same billed
    # row, so it reconciles to `ok` when the invoice matches the estimate, instead of the
    # false `fail` the bucket diff produced when no separate derived row existed (§7a).
    #
    # estimate side = Σ COALESCE(estimated_cost_usd, cost_usd) over billed rows (fixed
    # seats/pools have no per-token estimate, so they fall back to their own cost and add
    # zero variance) + Σ cost_usd over derived rows (pure estimates with no invoice yet).
    # billed_cost_usd/derived_cost_usd keep their bucketed reporting meaning; only the
    # variance uses the row estimate. pct is nil when billed is zero (never a fabricated
    # 0%). status ladder: ok/warn/fail on |pct| against RECONCILIATION_WARN/FAIL.
    def reconciliation
      rows = invoice_base
        .group(:provider, :cost_source)
        .pluck(:provider, :cost_source,
               Arel.sql("SUM(cost_usd)"),
               Arel.sql("SUM(COALESCE(estimated_cost_usd, cost_usd))"))

      by_provider = Hash.new { |h, k| h[k] = { billed: 0.0, derived: 0.0, estimate: 0.0 } }
      rows.each do |provider, source, cost, estimate|
        entry = by_provider[provider]
        if source == "billed"
          entry[:billed] += cost.to_f
          entry[:estimate] += estimate.to_f
        else
          entry[:derived] += cost.to_f
          entry[:estimate] += cost.to_f
        end
      end

      by_provider.map do |provider, sums|
        billed = sums[:billed]
        variance = billed - sums[:estimate]
        pct = billed.zero? ? nil : (variance / billed * 100).round(6)

        {
          provider: provider,
          billed_cost_usd: billed.round(6),
          derived_cost_usd: sums[:derived].round(6),
          variance_usd: variance.round(6),
          variance_pct: pct,
          status: reconciliation_status(pct)
        }
      end.sort_by { |row| -(row[:variance_usd].abs) }
    end

    # Spend grouped by provider (the billing-truth tool axis). Provider is the only tool-like
    # dimension billing_line_items carry — there is no tool_name/event_type on a billing row,
    # so per-tool MONEY is well-defined only at provider grain. cost_usd/billed/usage are
    # provider truth; billing_models lists the plans seen so the client can pick a tier chip.
    def by_provider
      rows = base
        .group(:provider, :cost_source)
        .pluck(:provider, :cost_source, Arel.sql("SUM(cost_usd)"), Arel.sql("SUM(tokens_in)"),
               Arel.sql("SUM(tokens_out)"), Arel.sql("COUNT(*)"))

      models = base.where.not(billing_model: nil).distinct.pluck(:provider, :billing_model)
        .each_with_object(Hash.new { |h, k| h[k] = [] }) { |(provider, model), acc| acc[provider] << model }

      by_provider = Hash.new do |h, k|
        h[k] = { provider: k, cost_usd: 0.0, billed_cost_usd: 0.0, usage_cost_usd: 0.0,
                 tokens_in: 0, tokens_out: 0, line_item_count: 0, billing_models: [],
                 fixed_cost_source: nil }
      end

      rows.each do |provider, source, cost, tokens_in, tokens_out, count|
        entry = by_provider[provider]
        amount = cost.to_f
        entry[:cost_usd] += amount
        # billed = the provider invoice; usage = the token-based estimate for the same provider.
        entry[source == "billed" ? :billed_cost_usd : :usage_cost_usd] += amount
        entry[:tokens_in] += tokens_in.to_i
        entry[:tokens_out] += tokens_out.to_i
        entry[:line_item_count] += count
      end

      by_provider.each { |provider, entry| entry[:billing_models] = models[provider].uniq.sort }
      fixed_sources = fixed_cost_sources
      by_provider.each { |provider, entry| entry[:fixed_cost_source] = fixed_sources[provider] }

      by_provider.values
        .map { |row| row.transform_values { |v| v.is_a?(Float) ? v.round(6) : v } }
        .sort_by { |row| -row[:cost_usd] }
    end

    # Where each provider's fixed (seat/pool/overage) cost comes from after the US 24
    # precedence: "invoice" when an invoice row survives (wins if both somehow do),
    # "connector" for connector-config rows, nil when the provider has no fixed rows.
    def fixed_cost_sources
      base.where(billing_model: CYCLE_WHOLE_MODELS)
        .distinct.pluck(:provider, Arel.sql("metadata->>'source'"))
        .each_with_object({}) do |(provider, source), acc|
          mapped = { "email_invoice" => "invoice", "connector_config" => "connector" }[source]
          next unless mapped

          acc[provider] = mapped if mapped == "invoice" || acc[provider].nil?
        end
    end

    # Per-connector coverage (AIX-719): share of each connector's spend attributed to a
    # person. Attributed = total − usage rows with no user_id (same definition as the summary
    # unattributed bucket). organization_connector_id is nullable, so usage rows never tagged
    # with a connector are surfaced as an explicit "unlinked" bucket rather than dropped.
    # coverage_ratio is in [0,1] (nil when the connector has no spend — never a fabricated 1.0).
    def coverage_by_connector
      totals = base
        .group(:organization_connector_id)
        .sum(:cost_usd)

      unattributed = base
        .where(billing_model: "usage", user_id: nil)
        .group(:organization_connector_id)
        .sum(:cost_usd)

      connector_ids = totals.keys.compact
      connectors_by_id = OrganizationConnector.where(id: connector_ids).index_by(&:id)

      totals.map do |connector_id, total|
        connector = connector_id && connectors_by_id[connector_id]
        unatt = unattributed[connector_id].to_f
        {
          organization_connector_id: connector_id,
          provider: connector&.connector_type,
          label: connector&.label,
          unlinked: connector_id.nil?,
          cost_usd: total.to_f.round(6),
          unattributed_cost_usd: unatt.round(6),
          coverage_ratio: coverage_ratio(total.to_f, unatt)
        }
      end.sort_by { |row| -row[:cost_usd] }
    end

    def by_model
      rows = base
        .where.not(model: nil)
        .group(:model, :cost_source)
        .pluck(:model, :cost_source, Arel.sql("SUM(cost_usd)"), Arel.sql("SUM(tokens_in)"), Arel.sql("SUM(tokens_out)"))

      # Cached / uncached input split per model, read from the typed token_breakdown jsonb
      # (same source as by_token_type). cache_read is cached input; input_uncached is fresh.
      token_split = base
        .where.not(model: nil)
        .group(:model)
        .pluck(
          :model,
          Arel.sql("COALESCE(SUM((token_breakdown->>'cache_read')::bigint), 0)"),
          Arel.sql("COALESCE(SUM((token_breakdown->>'input_uncached')::bigint), 0)")
        )
        .to_h { |model, cached, uncached| [ model, { cached: cached.to_i, uncached: uncached.to_i } ] }

      requests = request_count_by_model

      by_model = Hash.new do |h, k|
        h[k] = { model: k, cost_usd: 0.0, billed_cost_usd: 0.0, usage_cost_usd: 0.0, tokens_in: 0, tokens_out: 0,
                 input_cached: 0, input_uncached: 0, requests: 0,
                 premium: PremiumModelClassifier.premium?(k) }
      end

      rows.each do |model, source, cost, tokens_in, tokens_out|
        entry = by_model[model]
        amount = cost.to_f
        entry[:cost_usd] += amount
        # billed = a real invoice line for this model; usage = the token-based estimate.
        entry[source == "billed" ? :billed_cost_usd : :usage_cost_usd] += amount
        entry[:tokens_in] += tokens_in.to_i
        entry[:tokens_out] += tokens_out.to_i
      end

      by_model.each do |model, entry|
        split = token_split[model]
        if split
          entry[:input_cached] = split[:cached]
          entry[:input_uncached] = split[:uncached]
        end
        entry[:requests] = requests[model] || 0
      end

      by_model.values
        .map { |row| row.transform_values { |v| v.is_a?(Float) ? v.round(6) : v } }
        .sort_by { |row| -row[:cost_usd] }
    end

    def by_user
      rows = base
        .where.not(user_id: nil)
        .group(:user_id, :cost_source, :billing_model)
        .pluck(:user_id, :cost_source, :billing_model,
               Arel.sql("SUM(cost_usd)"), Arel.sql("SUM(tokens_in)"), Arel.sql("SUM(tokens_out)"))

      by_user = Hash.new do |h, k|
        h[k] = { user_id: k, cost_usd: 0.0, billed_cost_usd: 0.0, usage_cost_usd: 0.0,
                 seat_cost_usd: 0.0, tokens_in: 0, tokens_out: 0 }
      end

      rows.each do |user_id, source, billing_model, cost, tokens_in, tokens_out|
        entry = by_user[user_id]
        amount = cost.to_f
        entry[:cost_usd] += amount
        # billed = a real invoice line for this member; usage = the token-based estimate.
        entry[source == "billed" ? :billed_cost_usd : :usage_cost_usd] += amount
        entry[:seat_cost_usd] += amount if billing_model == "seat"
        entry[:tokens_in] += tokens_in.to_i
        entry[:tokens_out] += tokens_out.to_i
      end

      user_ids = by_user.keys
      users_by_id = User.where(id: user_ids).index_by(&:id)
      identity = identity_source_by_user(user_ids)

      by_user.values.map do |entry|
        user = users_by_id[entry[:user_id]]
        entry.merge(
          name: user&.name || "Unknown",
          email: user&.email,
          identity_source: identity[entry[:user_id]]
        ).transform_values { |v| v.is_a?(Float) ? v.round(6) : v }
      end.then { |rows_out| fold_non_contributors_by_user(rows_out) }
        .sort_by { |row| -row[:cost_usd] }
    end

    # AIX-861: for a project-scoped spend view, usage spend authored by
    # non-contributors folds into a single Unattributed row (cost/tokens stay in
    # the project total). No-op for org-wide spend (no project_id).
    def fold_non_contributors_by_user(rows)
      return rows if @project_id.blank?

      project = Project.find_by(id: @project_id)
      return rows if project.nil?

      Projects::UnattributedFolder.call(
        rows, Projects::ContributorUserIds.call(project),
        user_id_key: :user_id,
        sum_keys: %i[cost_usd billed_cost_usd usage_cost_usd seat_cost_usd tokens_in tokens_out],
        unattributed_overrides: { name: "Unattributed", email: nil, identity_source: nil }
      )
    end

    # Identity source per user (AIX-719): which signal attributed this member's events.
    # Primary signal is the dominant tool_events.metadata->>'correlation_method' over the
    # period (set by Ai::CorrelationService). Events attributed directly at ingest carry a
    # user_id but no correlation_method; for those (and as a fallback) we use the member's
    # connected UserToolAccount.tool_name. Returns nil when neither signal exists.
    def identity_source_by_user(user_ids)
      return {} if user_ids.blank?

      method_by_user = dominant_correlation_method(user_ids)
      tool_by_user = tool_account_by_user(user_ids)

      user_ids.index_with do |uid|
        method_by_user[uid] || tool_by_user[uid]
      end
    end

    # Usage spend grouped by project (project_id IS NOT NULL), joined to projects for
    # name/slug, sorted by cost descending. Usage rows with no project_id fall into the
    # summary `no_project_cost_usd` bucket; seat/cloud stay in `org_level_cost_usd`. So
    # Σ(by_project) + no_project_cost_usd + org_level_cost_usd == total (conservation).
    #
    # Per project row mirrors by_user: billed_cost_usd (Σ cost_source=billed, the invoice
    # share tied to the project) vs usage_cost_usd (Σ cost_source=derived, the token
    # estimate), tokens_in/out, and project_source — the signal that tied spend to the
    # project (mirrors by_user's identity_source; null when no project signal exists).
    def by_project
      rows = base
        .where(billing_model: "usage")
        .where.not(project_id: nil)
        .group(:project_id, :cost_source)
        .pluck(:project_id, :cost_source,
               Arel.sql("SUM(cost_usd)"), Arel.sql("SUM(tokens_in)"), Arel.sql("SUM(tokens_out)"))

      by_project = Hash.new do |h, k|
        h[k] = { project_id: k, cost_usd: 0.0, billed_cost_usd: 0.0, usage_cost_usd: 0.0,
                 tokens_in: 0, tokens_out: 0 }
      end

      rows.each do |project_id, source, cost, tokens_in, tokens_out|
        entry = by_project[project_id]
        amount = cost.to_f
        entry[:cost_usd] += amount
        # billed = a real invoice line tied to this project; usage = the token-based estimate.
        entry[source == "billed" ? :billed_cost_usd : :usage_cost_usd] += amount
        entry[:tokens_in] += tokens_in.to_i
        entry[:tokens_out] += tokens_out.to_i
      end

      project_ids = by_project.keys
      projects_by_id = Project.where(id: project_ids).index_by(&:id)
      sources = project_source_by_project(project_ids)

      by_project.values.map do |entry|
        project = projects_by_id[entry[:project_id]]
        entry.merge(
          name: project&.name || "Unknown",
          slug: project&.slug,
          project_source: sources[entry[:project_id]]
        ).transform_values { |v| v.is_a?(Float) ? v.round(6) : v }
      end.sort_by { |row| -row[:cost_usd] }
    end

    # Project source per project (mirrors identity_source_by_user): which signal tied
    # spend to the project. tool_events carry no dedicated project-correlation method the
    # way they carry a user correlation_method, so the signal IS the tool that produced the
    # events attributed to the project — the dominant tool_events.tool_name for that
    # project_id over the period (e.g. anthropic_api, claude_code, cursor). Returns nil for
    # a project with no tool_events in the window.
    def project_source_by_project(project_ids)
      return {} if project_ids.blank?

      dominant_tool_name(project_ids)
    end

    # Daily spend series keyed by period_start, split billed vs derived, plus the fixed lane.
    # fixed_cost_usd (seat/pool/overage) is a flat contract accrual: it sits in its own series
    # so the client can draw it apart from consumption and keep it out of the billed-vs-usage
    # calibration (a subscription has no per-token marginal price).
    def trend
      rows = base
        .group(:period_start, :cost_source, :billing_model)
        .pluck(:period_start, :cost_source, :billing_model, Arel.sql("SUM(cost_usd)"))

      by_date = Hash.new { |h, k| h[k] = { date: k, billed_cost_usd: 0.0, derived_cost_usd: 0.0, fixed_cost_usd: 0.0, cost_usd: 0.0 } }
      rows.each do |date, source, billing_model, cost|
        # Clamp a cycle row that opened before the window to the window start, so it plots
        # in-range instead of off the left edge (AIX-844). Daily rows are unaffected.
        key = (start_date ? [ date.to_date, start_date ].max : date.to_date).iso8601
        entry = by_date[key]
        amount = cost.to_f
        entry[source == "billed" ? :billed_cost_usd : :derived_cost_usd] += amount
        entry[:fixed_cost_usd] += amount if CYCLE_WHOLE_MODELS.include?(billing_model)
        entry[:cost_usd] += amount
      end

      by_date.values.sort_by { |row| row[:date] }.map do |row|
        row.transform_values { |v| v.is_a?(Float) ? v.round(6) : v }
      end
    end

    # Watermark for the trend's Billed line: the latest date for which a real billed invoice
    # line exists (newest period_start among cost_source=billed rows in the period). The
    # frontend stops the Billed series here so it never draws invoice data past where real
    # invoices end. Null when the period has no billed rows.
    def trend_as_of
      latest = base.where(cost_source: "billed").maximum(:period_start)
      latest&.to_date&.iso8601
    end

    def user_summary(user_id)
      scope = for_user(user_id)
      by_source = scope.group(:cost_source).pluck(:cost_source, Arel.sql("SUM(cost_usd)")).to_h.transform_values(&:to_f)
      by_billing_model = scope.where.not(provider: BillingLineItem::ESTIMATE_ONLY_PROVIDERS)
        .group(:billing_model).pluck(:billing_model, Arel.sql("SUM(cost_usd)")).to_h.transform_values(&:to_f)
      premium = premium_split(scope)
      cache = cache_and_econ(scope)

      {
        total_cost_usd: by_source.values.sum.round(6),
        billed_cost_usd: (by_source["billed"] || 0.0).round(6),
        derived_cost_usd: (by_source["derived"] || 0.0).round(6),
        premium_cost_usd: premium[:premium_cost_usd],
        premium_pct: premium[:premium_pct],
        cache_hit_rate: cache[:cache_hit_rate],
        blended_cost_per_mtok: cache[:blended_cost_per_mtok],
        by_billing_model: by_billing_model.transform_values { |v| v.round(6) },
        by_token_type: user_by_token_type(user_id)
      }
    end

    def user_by_provider(user_id)
      rows = for_user(user_id)
        .group(:provider)
        .pluck(:provider, Arel.sql("SUM(cost_usd)"), Arel.sql("SUM(tokens_in)"),
               Arel.sql("SUM(tokens_out)"), Arel.sql("COUNT(*)"))

      models = for_user(user_id).where.not(billing_model: nil).distinct.pluck(:provider, :billing_model)
        .each_with_object(Hash.new { |h, k| h[k] = [] }) { |(provider, model), acc| acc[provider] << model }

      rows.map do |provider, cost, tokens_in, tokens_out, count|
        {
          provider: provider,
          cost_usd: cost.to_f.round(6),
          tokens_in: tokens_in.to_i,
          tokens_out: tokens_out.to_i,
          line_item_count: count,
          billing_models: models[provider].uniq.sort
        }
      end.sort_by { |row| -row[:cost_usd] }
    end

    # Usage spend grouped by project for ONE user (the Personal "your projects" attribution).
    # Org-level by_project splits the whole org across projects; this narrows to the member's
    # own usage rows so the Personal tab shows where that person's spend landed. Usage rows
    # with no project_id are dropped (same as the org view's no_project bucket).
    def user_by_project(user_id)
      rows = for_user(user_id)
        .where(billing_model: "usage")
        .where.not(project_id: nil)
        .group(:project_id)
        .pluck(:project_id, Arel.sql("SUM(cost_usd)"))

      projects_by_id = Project.where(id: rows.map(&:first)).index_by(&:id)

      rows.map do |project_id, cost|
        project = projects_by_id[project_id]
        { project_id: project_id, name: project&.name || "Unknown", slug: project&.slug, cost_usd: cost.to_f.round(6) }
      end.sort_by { |row| -row[:cost_usd] }
    end

    # Per-connector spend for ONE user (Personal "Sources & coverage"). Coverage is always
    # 1.0 here by construction: a row scoped to a real user_id is, by definition, attributed —
    # so we surface the connector split (where this member's spend came from) rather than an
    # attribution ratio. Connector-less rows fall into an explicit "unlinked" bucket.
    def user_coverage_by_connector(user_id)
      totals = for_user(user_id).group(:organization_connector_id).sum(:cost_usd)

      connector_ids = totals.keys.compact
      connectors_by_id = OrganizationConnector.where(id: connector_ids).index_by(&:id)

      totals.map do |connector_id, total|
        connector = connector_id && connectors_by_id[connector_id]
        {
          organization_connector_id: connector_id,
          provider: connector&.connector_type,
          label: connector&.label,
          unlinked: connector_id.nil?,
          cost_usd: total.to_f.round(6),
          unattributed_cost_usd: 0.0,
          coverage_ratio: total.to_f.positive? ? 1.0 : nil
        }
      end.sort_by { |row| -row[:cost_usd] }
    end

    def user_by_model(user_id)
      for_user(user_id)
        .where.not(model: nil)
        .group(:model)
        .pluck(:model, Arel.sql("SUM(cost_usd)"), Arel.sql("SUM(tokens_in)"), Arel.sql("SUM(tokens_out)"))
        .map do |model, cost, tokens_in, tokens_out|
          { model: model, cost_usd: cost.to_f.round(6), tokens_in: tokens_in.to_i, tokens_out: tokens_out.to_i,
            premium: PremiumModelClassifier.premium?(model) }
        end
        .sort_by { |row| -row[:cost_usd] }
    end

    def user_trend(user_id)
      rows = for_user(user_id)
        .group(:period_start, :cost_source)
        .pluck(:period_start, :cost_source, Arel.sql("SUM(cost_usd)"))

      by_date = Hash.new { |h, k| h[k] = { date: k, billed_cost_usd: 0.0, derived_cost_usd: 0.0, cost_usd: 0.0 } }
      rows.each do |date, source, cost|
        entry = by_date[date.to_date.iso8601]
        amount = cost.to_f
        entry[source == "billed" ? :billed_cost_usd : :derived_cost_usd] += amount
        entry[:cost_usd] += amount
      end

      by_date.values.sort_by { |row| row[:date] }.map do |row|
        row.transform_values { |v| v.is_a?(Float) ? v.round(6) : v }
      end
    end

    # Month-to-date run-rate forecast for the current calendar month. Usage and
    # cloud_cost are daily-grain so they extrapolate linearly; seat lands once per
    # cycle, so its month total is added whole (never extrapolated).
    def user_forecast(user_id, budget_cents: nil)
      month_start = Date.current.beginning_of_month
      today = Date.current
      days_in_month = Date.current.end_of_month.day
      days_elapsed = [ (today - month_start).to_i + 1, 1 ].max

      month_scope = BillingLineItem.for_organization(organization).without_superseded_connector_rows
        .where(user_id: user_id, period_start: month_start..today)

      usage_cloud_mtd = month_scope.where(billing_model: %w[usage cloud_cost]).sum(:cost_usd).to_f
      seat_this_month = month_scope.where(billing_model: CYCLE_WHOLE_MODELS).sum(:cost_usd).to_f

      run_rate = usage_cloud_mtd / days_elapsed * days_in_month
      forecast = seat_this_month + run_rate
      month_to_date = usage_cloud_mtd + seat_this_month

      budget_usd = budget_cents ? budget_cents / 100.0 : nil
      projected_pct = budget_usd && budget_usd.positive? ? (forecast / budget_usd * 100).round(1) : nil
      prior_month_same_days = prior_month_same_days_total(month_start, days_elapsed, user_id: user_id)

      {
        month_to_date_usd: month_to_date.round(6),
        forecast_month_end_usd: forecast.round(6),
        prior_month_same_days_usd: prior_month_same_days.round(6),
        days_elapsed: days_elapsed,
        days_in_month: days_in_month,
        budget_cents: budget_cents,
        budget_usd: budget_usd&.round(2),
        projected_vs_budget_pct: projected_pct
      }
    end

    private

    # Count of distinct unresolved actor identifiers behind the mappable (__Untracked__)
    # spend — the "N identities to map" figure for the coverage CTA. Reuses the Task 02
    # orphans query so the number matches that surface exactly.
    def unmapped_actor_count
      Billing::UnmappedActorsQuery.new(
        organization: organization,
        start_date: event_start_date,
        end_date: end_date
      ).call.length
    end

    # Fraction of total spend that has a home (attributed to a person or org-level by
    # nature: seat/cloud). The complement is the un-allocatable usage remainder with no
    # actor token signal (user_id IS NULL), which Task 04 sub-buckets. In [0,1]; nil when
    # there is no spend (never a fabricated 1.0). PDF §05 "Coverage is published as
    # coverage_ratio".
    def coverage_ratio(total, unattributed)
      return nil unless total.positive?

      (((total - unattributed) / total).clamp(0.0, 1.0)).round(4)
    end

    # Maps a raw metadata attribution hint onto its bucket label. Missing/unknown -> the
    # __Pooled__ default (documented in unattributed_by_bucket).
    def bucket_label(attribution)
      case attribution
      when "untracked" then "__Untracked__"
      when "deleted" then "__Deleted__"
      else "__Pooled__"
      end
    end

    # Premium-tier spend split for a scope. Premium is derived per canonical model via
    # PremiumModelClassifier (the single source of tier truth). premium_pct is premium /
    # total scope spend (guards divide-by-zero -> nil). Rows without a model (seat/cloud)
    # are never premium and count only toward the denominator.
    def premium_split(scope)
      by_model = scope.where.not(model: nil).group(:model).sum(:cost_usd)
      # Aixle Flow rows with unknown tokens are left out of premium share (numerator and
      # denominator); their cost still counts everywhere else (US 16).
      excluded_by_model = scope.where.not(model: nil).group(:model).sum(unknown_tokens_sql("premium_excluded_cost_usd"))
      premium_cost = by_model.sum do |model, cost|
        PremiumModelClassifier.premium?(model) ? cost.to_f - excluded_by_model[model].to_f : 0.0
      end
      total = scope.sum(:cost_usd).to_f - scope.sum(unknown_tokens_sql("premium_excluded_cost_usd")).to_f
      pct = total.positive? ? (premium_cost / total * 100).round(1) : nil

      { premium_cost_usd: premium_cost.round(6), premium_pct: pct }
    end

    # Usage+cloud spend over the SAME first-N-days of the prior calendar month — the only
    # fair comparison for a partial month. Scoped to a user when user_id is given.
    def prior_month_same_days_total(current_month_start, days_elapsed, user_id: :__all__)
      prior_start = current_month_start - 1.month
      window_end = [ prior_start + (days_elapsed - 1), prior_start.end_of_month ].min

      scope = BillingLineItem.for_organization(organization).without_superseded_connector_rows
        .where(billing_model: %w[usage cloud_cost], period_start: prior_start..window_end)
      scope = scope.where(user_id: user_id) unless user_id == :__all__
      scope.sum(:cost_usd).to_f
    end

    # Cache-hit rate and blended $/Mtok for a scope over usage rows. cache_hit_rate =
    # cache_read / (input_uncached + cache_read) — cached input as a share of TOTAL input
    # (fresh + cached), read explicitly from the typed token_breakdown so the denominator
    # is honest and self-documenting (AIX-719). blended_cost_per_mtok = cost /
    # (total_tokens / 1e6) over tokens_in+tokens_out. Both guard divide-by-zero -> nil.
    def cache_and_econ(scope)
      usage = scope.where(billing_model: "usage")
      tt = token_type_totals(usage)
      cache_read = tt["cache_read"]
      cache_write = tt["cache_write_5m"] + tt["cache_write_1h"]
      input_uncached = tt["input_uncached"]
      tokens_in = usage.sum(:tokens_in).to_i
      tokens_out = usage.sum(:tokens_out).to_i
      cost = usage.sum(:cost_usd).to_f

      # Aixle Flow rows with unknown tokens (NULL) are carried in metadata.unknown_tokens and
      # removed from numerator and denominator of both ratios; non-Flow rows contribute 0.
      unknown = unknown_token_totals(usage)
      hit_read = cache_read - unknown[:cache_excluded_cache_read_tokens]
      input_total = input_uncached + cache_read - unknown[:cache_excluded_input_tokens] - unknown[:cache_excluded_cache_read_tokens]
      total_tokens = tokens_in + tokens_out - unknown[:rate_excluded_tokens]
      rate_cost = cost - unknown[:rate_excluded_cost_usd]
      hit_rate = input_total.positive? ? (hit_read.to_f / input_total).round(4) : nil
      per_mtok = total_tokens.positive? ? (rate_cost / (total_tokens / 1_000_000.0)).round(6) : nil

      {
        cache_read_tokens: cache_read,
        cache_write_tokens: cache_write,
        cache_hit_rate: hit_rate,
        blended_cost_per_mtok: per_mtok
      }
    end

    # Literal SQL per metadata.unknown_tokens key (0 for rows without it, i.e. every non-Flow
    # row). Fixed strings, never interpolated, so no caller input can reach the SQL.
    UNKNOWN_TOKENS_SQL = {
      "rate_excluded_cost_usd" => "COALESCE((metadata->'unknown_tokens'->>'rate_excluded_cost_usd')::numeric, 0)",
      "rate_excluded_tokens" => "COALESCE((metadata->'unknown_tokens'->>'rate_excluded_tokens')::numeric, 0)",
      "cache_excluded_input_tokens" => "COALESCE((metadata->'unknown_tokens'->>'cache_excluded_input_tokens')::numeric, 0)",
      "cache_excluded_cache_read_tokens" => "COALESCE((metadata->'unknown_tokens'->>'cache_excluded_cache_read_tokens')::numeric, 0)",
      "premium_excluded_cost_usd" => "COALESCE((metadata->'unknown_tokens'->>'premium_excluded_cost_usd')::numeric, 0)"
    }.freeze

    UNKNOWN_TOKEN_KEYS = %w[
      rate_excluded_cost_usd rate_excluded_tokens cache_excluded_input_tokens cache_excluded_cache_read_tokens
    ].freeze

    COST_BY_BASIS_SQL = {
      "reported" => "COALESCE((metadata->'cost_by_basis'->>'reported')::numeric, 0)",
      "estimated" => "COALESCE((metadata->'cost_by_basis'->>'estimated')::numeric, 0)",
      "credit_based" => "COALESCE((metadata->'cost_by_basis'->>'credit_based')::numeric, 0)",
      "unknown" => "COALESCE((metadata->'cost_by_basis'->>'unknown')::numeric, 0)"
    }.freeze

    def unknown_tokens_sql(key)
      Arel.sql(UNKNOWN_TOKENS_SQL.fetch(key))
    end

    def unknown_token_totals(usage)
      selects = UNKNOWN_TOKEN_KEYS.map { |key| "COALESCE(SUM(#{UNKNOWN_TOKENS_SQL.fetch(key)}), 0)" }
      row = usage.pluck(Arel.sql(selects.join(", "))).first || []
      UNKNOWN_TOKEN_KEYS.each_with_index.to_h { |key, i| [ key.to_sym, row[i].to_f ] }
    end

    # Aixle Flow usage cost for the scope: total, by display basis (`unknown` priced by
    # Insights reads as estimated at the UI), and the share that is Untracked (no person).
    def partner_usage
      flow = base.where(provider: BillingLineItem::ESTIMATE_ONLY_PROVIDERS, billing_model: "usage")
      by_basis = COST_BY_BASIS_SQL.to_h do |basis, sql|
        [ basis, flow.sum(Arel.sql(sql)).to_f.round(6) ]
      end

      {
        cost: flow.sum(:cost_usd).to_f.round(6),
        by_basis: by_basis,
        untracked: flow.where(user_id: nil).sum(:cost_usd).to_f.round(6)
      }
    end

    # Sums each token_type across a usage scope from the token_breakdown jsonb map.
    # Returns a Hash keyed by every BillingLineItem::TOKEN_TYPES value (0 when absent),
    # so callers can rely on all six keys being present. Rows written before the
    # token_breakdown column (default '{}') simply contribute 0 to every type.
    def token_type_totals(scope)
      usage = scope.where(billing_model: "usage")
      totals = BillingLineItem::TOKEN_TYPES.index_with { 0 }
      selects = BillingLineItem::TOKEN_TYPES.map do |type|
        "COALESCE(SUM((token_breakdown->>'#{type}')::bigint), 0) AS #{type}"
      end
      row = usage.pluck(Arel.sql(selects.join(", "))).first
      return totals if row.nil?

      BillingLineItem::TOKEN_TYPES.each_with_index { |type, i| totals[type] = row[i].to_i }
      totals
    end

    def reconciliation_status(pct)
      return "ok" if pct.nil?

      magnitude = pct.abs
      return "fail" if magnitude >= RECONCILIATION_FAIL_PCT
      return "warn" if magnitude >= RECONCILIATION_WARN_PCT

      "ok"
    end

    def for_user(user_id)
      base.where(user_id: user_id)
    end

    attr_reader :organization, :start_date, :end_date, :project_id, :provider

    # Base scope without estimate-only providers (Aixle Flow): what the invoice, the
    # billing-model ledger and the reconciliation are built from.
    def invoice_base
      base.where.not(provider: BillingLineItem::ESTIMATE_ONLY_PROVIDERS)
    end

    # Base scope over the period. When a project is selected, narrow to that project's rows:
    # only usage lines carry a project_id, so seat/pool/overage/cloud_cost (org-level, always
    # project_id: nil) drop out and the summary describes just that project's metered spend.
    # A provider filter narrows to one vendor's rows (billing_line_items carry provider).
    # Connector seat rows superseded by a parsed invoice are excluded unless asked (US 24).
    #
    # Date bounds are optional (AIX-831): nil start AND nil end means no period filter at
    # all (true "All Time"). A single nil bound yields a beginless/endless range so one side
    # can stay open. Pure aggregation needs no dense date spine, so an unbounded scan is fine.
    def base(include_superseded: false)
      scope = BillingLineItem.for_organization(organization)
      scope = scope.in_period(start_date..end_date) if start_date || end_date
      scope = scope.without_superseded_connector_rows unless include_superseded
      scope = scope.where(project_id: project_id) if project_id
      scope = scope.where(provider: provider) if provider
      scope
    end

    # Request (event) count per model from tool_events over the period. Line items are
    # daily/cycle aggregates, so the honest per-model "requests" figure is the raw event
    # count — the same event plane the activity charts use. Models with no events map to 0.
    def request_count_by_model
      tool_events_in_period
        .where.not(model: nil)
        .group(:model)
        .count
    end

    # Dominant correlation_method per user from tool_events over the period. Picks the
    # method with the highest event count per user (ties broken by count then method name).
    def dominant_correlation_method(user_ids)
      rows = tool_events_in_period
        .where(user_id: user_ids)
        .where("metadata->>'correlation_method' IS NOT NULL")
        .group(:user_id, Arel.sql("metadata->>'correlation_method'"))
        .pluck(:user_id, Arel.sql("metadata->>'correlation_method'"), Arel.sql("COUNT(*)"))

      by_user = {}
      best = {}
      rows.each do |user_id, method, count|
        if best[user_id].nil? || count > best[user_id]
          best[user_id] = count
          by_user[user_id] = method
        end
      end
      by_user
    end

    # Connected tool_name per user (fallback identity signal for ingest-attributed events).
    def tool_account_by_user(user_ids)
      UserToolAccount
        .joins(:organization_membership)
        .where(organization_memberships: { user_id: user_ids, organization_id: organization.id })
        .pluck(Arel.sql("organization_memberships.user_id"), :tool_name)
        .each_with_object({}) { |(user_id, tool_name), acc| acc[user_id] ||= tool_name }
    end

    # Dominant tool_events.tool_name per project over the period — the signal that tied
    # spend to the project (mirrors dominant_correlation_method for users). Picks the
    # tool_name with the highest event count per project. Projects with no events map to nil.
    def dominant_tool_name(project_ids)
      rows = tool_events_in_period
        .where(project_id: project_ids)
        .group(:project_id, :tool_name)
        .pluck(:project_id, :tool_name, Arel.sql("COUNT(*)"))

      by_project = {}
      best = {}
      rows.each do |project_id, tool_name, count|
        if best[project_id].nil? || count > best[project_id]
          best[project_id] = count
          by_project[project_id] = tool_name
        end
      end
      by_project
    end

    EVENT_WINDOW_MAX_DAYS = Billing::UnmappedActorsQuery::EVENT_WINDOW_MAX_DAYS

    def event_start_date
      return start_date if start_date

      @event_start_date ||= begin
        floor = (end_date || Date.current) - EVENT_WINDOW_MAX_DAYS
        earliest = base.minimum(:period_start)&.to_date
        earliest ? [ earliest, floor ].max : floor
      end
    end

    def tool_events_in_period
      ToolEvent.for_organization(organization)
        .in_range(event_start_date.beginning_of_day, end_date&.end_of_day)
    end
  end
end
