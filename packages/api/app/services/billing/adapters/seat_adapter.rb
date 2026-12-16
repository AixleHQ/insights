# frozen_string_literal: true

module Billing
  module Adapters
    # Materializes organization_connectors.config seat/billing blob into one `seat` line
    # item per billing cycle. native_amount/native_unit preserve the provider's original
    # figure before USD normalization. The config blob is a point-in-time snapshot, so one
    # row per cycle is the correct grain; re-running restamps the same cycle row idempotently.
    # Exception: Cursor pool/overage are spread into day-grain rows (see daily_rows).
    class SeatAdapter
      SEAT_CONNECTOR_TYPES = %w[cursor github_copilot anthropic].freeze

      def initialize(organization:, start_date:, end_date:)
        @organization = organization
        @start_date = start_date
        @end_date = end_date
      end

      def call
        connectors.flat_map { |connector| build_line_items(connector) }
      end

      private

      attr_reader :organization, :start_date, :end_date

      def connectors
        organization.organization_connectors
          .active
          .where(connector_type: SEAT_CONNECTOR_TYPES)
      end

      # One connector yields either a single fixed `seat` row (historical default) or, when
      # config exposes the committed-pool vs on-demand-overage split, two rows: `pool` +
      # `overage`. Conservation holds: pool.cost_usd + overage.cost_usd == the single seat
      # row's invoice (no dollar moved or invented).
      def build_line_items(connector)
        cycle_snapshots(connector).flat_map do |snapshot|
          forms = billing_forms_for(connector.connector_type, snapshot)
          next [] if forms.empty?

          cycle_start, cycle_end = cycle_window_for(snapshot)
          forms.flat_map do |form|
            row = build_row(connector, snapshot, cycle_start, cycle_end, **form)
            daily_allocation?(connector, row) ? daily_rows(row, snapshot, cycle_start, cycle_end) : [ row ]
          end
        end
      end

      # Cursor's /teams/spend is a cycle-to-date lump with no per-day figure, so a calendar
      # filter cannot tell which days it belongs to (AIX-844). Pool/overage are spread over
      # the elapsed cycle days instead, weighted by when the spend actually happened.
      def daily_allocation?(connector, row)
        connector.cursor? && %w[pool overage].include?(row[:billing_model])
      end

      # Weights, best source first: the vendor's own per-day chargedCents (covers Cloud Agent
      # runs that emit no telemetry), then our Cursor event counts, then an even split.
      # The weights only date the spend; the cycle total stays the /teams/spend figure.
      def daily_rows(row, config, cycle_start, cycle_end)
        days = (cycle_start..[ [ cycle_end, Date.current ].min, cycle_start ].max).to_a
        allocation, weights = daily_weights(row[:billing_model], config, days)
        series = SeatProration.call(invoice_usd: row[:cost_usd], cycle_start: days.first,
                                    cycle_end: days.last, weights: weights)[:daily_series]
        shared = { "cycle_start" => cycle_start.iso8601, "cycle_end" => cycle_end.iso8601,
                   "allocation" => allocation }

        days.zip(series).map do |day, cost|
          row.merge(
            period_grain: "day", period_start: day, period_end: day,
            cost_usd: cost, native_amount: (cost * 100).round(6),
            metadata: row[:metadata].except("daily_seat_cost_usd", "dead_seats", "waste_usd")
                                    .merge(shared, dead_seat_metadata(row[:billing_model], config, cost))
          )
        end
      end

      def daily_weights(billing_model, config, days)
        vendor = vendor_daily_cents(billing_model, config, days)
        return [ "vendor_spend", vendor ] if vendor.sum.positive?

        events = cursor_event_counts(days)
        events.sum.positive? ? [ "events", events ] : [ "even", nil ]
      end

      # config["daily_spend_cents"] is written by CursorSyncJob from /teams/filtered-usage-events.
      def vendor_daily_cents(billing_model, config, days)
        daily = config["daily_spend_cents"] || {}
        key = billing_model == "overage" ? "overage" : "included"
        days.map { |day| daily.dig(day.iso8601, key).to_f }
      end

      def cursor_event_counts(days)
        @cursor_event_counts ||= {}
        counts = @cursor_event_counts[[ days.first, days.last ]] ||= organization.tool_events
          .where(tool_name: "cursor", occurred_at: days.first.beginning_of_day..days.last.end_of_day)
          .group("DATE(occurred_at)").count
        days.map { |day| counts[day].to_i }
      end

      # The open-cycle config plus the closed cycles (Cursor) / months (Copilot) backfilled on
      # first connect or finalized after a rollover (AIX-886). Closed entries carry no
      # seat_count, so their rows leave quantity blank rather than stamp today's count on a past
      # cycle. A closed entry wins a shared start: it was fetched after the period ended, while the
      # open snapshot froze at the last sync before it did.
      def cycle_snapshots(connector)
        config = connector.config || {}
        closed = Array(config["closed_cycles"])
        closed_starts = closed.map { |c| cycle_start_raw(c).to_s }
        open = closed_starts.include?(cycle_start_raw(config).to_s) ? [] : [ config ]
        open + closed
      end

      def build_row(connector, config, cycle_start, cycle_end, billing_model:, cost:, native_amount:, native_unit:)
        proration = SeatProration.call(invoice_usd: cost, cycle_start: cycle_start, cycle_end: cycle_end)

        {
          organization_id: organization.id,
          organization_connector_id: connector.id,
          user_id: nil,
          project_id: nil,
          provider: connector.connector_type,
          billing_model: billing_model,
          period_grain: "cycle",
          period_start: cycle_start,
          period_end: cycle_end,
          model: nil,
          subproduct: nil,
          cost_usd: cost,
          cost_source: "billed",
          native_amount: native_amount,
          native_unit: native_unit,
          quantity: config["seat_count"],
          metadata: {
            "source" => "connector_config",
            "daily_seat_cost_usd" => proration[:daily_seat_cost_usd],
            "days_in_cycle" => proration[:days_in_cycle]
          }.merge(dead_seat_metadata(billing_model, config, cost))
        }
      end

      # Dead-seat waste for fixed lanes (seat/pool only — overage is variable), and only when
      # config carries an activity signal (active_users). Cursor's seat_count has no per-seat
      # activity flag, so it emits no active_users and this no-ops there (no fabricated waste).
      def dead_seat_metadata(billing_model, config, cost)
        return {} unless %w[seat pool].include?(billing_model)

        seat_count = config["seat_count"].to_i
        active_users = config["active_users"]
        return {} if seat_count <= 0 || active_users.nil?

        dead_seats = [ seat_count - active_users.to_i, 0 ].max
        per_seat = cost / seat_count
        { "dead_seats" => dead_seats, "waste_usd" => (dead_seats * per_seat).round(6) }
      end

      # Billing-form hashes for a connector's config. Cursor exposes included_spend_cents +
      # overage_spend_cents, so it splits into pool + overage (overallSpendCents is gone as of
      # AIX-759 — included_spend_cents is the pool truth). Copilot stays a single fixed row.
      def billing_forms_for(connector_type, config)
        case connector_type
        when "cursor" then cursor_forms(config)
        when "github_copilot" then copilot_forms(config)
        when "anthropic" then anthropic_forms(config)
        else []
        end
      end

      # pool = spend inside the included allowance; overage = spend above it. Legacy configs
      # (pre-AIX-759) carry only overall_spend_cents and no included_spend_cents; for those
      # fall back to the single seat row rather than misclassify.
      def cursor_forms(config)
        included = config["included_spend_cents"]
        overage = config["overage_spend_cents"]

        if included.nil?
          overall = config["overall_spend_cents"]
          return [] if overall.nil?

          # Legacy snapshot: can't separate pool from overage -> keep one seat row.
          return [ { billing_model: "seat", cost: cents_to_usd(overall), native_amount: overall, native_unit: "cents" } ]
        end

        [
          { billing_model: "pool", cost: cents_to_usd(included), native_amount: included, native_unit: "cents" },
          { billing_model: "overage", cost: cents_to_usd(overage.to_f), native_amount: overage.to_f, native_unit: "cents" }
        ]
      end

      # net_amount/total_amount (a seat invoice) is never written by the sync — kept for configs
      # that carry one. What the sync does write is overage_cost_usd: the billed netAmount above
      # the included allowance for the month (AIX-886), i.e. variable on-demand overage.
      def copilot_forms(config)
        net = config["net_amount"] || config["total_amount"]
        return [ { billing_model: "seat", cost: net.to_f.round(6), native_amount: net, native_unit: "usd" } ] unless net.nil?

        overage = config["overage_cost_usd"]
        return [] if overage.nil?

        [ { billing_model: "overage", cost: overage.to_f.round(6), native_amount: overage, native_unit: "usd" } ]
      end

      # claude.ai subscription seats. Anthropic's Admin API gives the seat COUNT but never the
      # per-seat price, so that fixed rate is operator-entered as price_per_seat_usd. Separate
      # lane from Anthropic API usage, so the two sum without overlap. No price/seats -> no row.
      def anthropic_forms(config)
        seat_count = config["seat_count"].to_i
        price = config["price_per_seat_usd"].to_f
        return [] if seat_count <= 0 || price <= 0

        cost = (seat_count * price).round(6)
        [ { billing_model: "seat", cost: cost, native_amount: seat_count, native_unit: "seats" } ]
      end

      def cents_to_usd(cents)
        (cents.to_f / 100).round(6)
      end

      # Resolves the [cycle_start, cycle_end] window the row is stamped with. Subscription
      # vendors (Cursor) carry billing_cycle_start — honored verbatim, end derived as
      # start + 1 month - 1 day so a cycle-to-date figure lands in the queried window
      # (AIX-759: calendar snapping dropped mid-month cycles). Copilot's billing_period_start is
      # a month's 1st, so the same rule yields that calendar month. No start at all (Anthropic
      # seats) -> current calendar-month window.
      def cycle_window_for(config)
        raw = cycle_start_raw(config)
        if raw.present?
          begin
            start = Date.parse(raw.to_s)
            return [ start, (start + 1.month - 1.day) ]
          rescue ArgumentError, Date::Error
            # fall through to calendar month
          end
        end

        start = Date.current.beginning_of_month
        [ start, start.end_of_month ]
      end

      # Cursor stamps billing_cycle_start; Copilot stamps billing_period_start (a calendar month).
      def cycle_start_raw(config)
        config["billing_cycle_start"].presence || config["billing_period_start"]
      end
    end
  end
end
