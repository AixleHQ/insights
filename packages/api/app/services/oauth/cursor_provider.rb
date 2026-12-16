# frozen_string_literal: true

module Oauth
  class CursorProvider < BaseProvider
    API_URL = "https://api.cursor.com"
    PAGE_SIZE = 100
    EVENTS_PAGE_SIZE = 1000
    # Closed cycles backfilled on first connect (~90 days, matching the usage connectors).
    CLOSED_CYCLE_BACKFILL = 3

    # Cursor uses API-key auth (Basic Auth: key + empty password), not OAuth.
    # No authorize_endpoint / exchange_code / refresh_token! — key is stored directly
    # in connector.access_token by the create action.
    def test_connection
      response = members_response
      case response.status
      when 200
        { success: true }
      when 401, 403
        { success: false, error: "Invalid or unauthorised Cursor API key." }
      else
        { success: false, error: "Cursor API error: HTTP #{response.status}" }
      end
    rescue Faraday::Error => e
      { success: false, error: "Connection error: #{e.message}" }
    end

    # Returns { seat_count: Integer } — active members only (isRemoved: false).
    def fetch_seats
      response = members_response
      raise_for_auth!(response, "/teams/members")
      raise "Cursor /teams/members returned HTTP #{response.status}" unless response.success?

      data    = JSON.parse(response.body)
      members = Array(data["teamMembers"])
      { seat_count: members.reject { |m| m["isRemoved"] }.count }
    end

    # Paginates POST /teams/spend and aggregates across all pages.
    #
    # Field semantics (verified live, AIX-759): spendCents = overage (above allowance),
    # includedSpendCents = pool (inside allowance). There's no overallSpendCents, so overall is
    # derived as included + overage (the old code read overallSpendCents and dropped all
    # included-allowance spend when absent). subscriptionCycleStart is epoch ms — Cursor bills
    # per subscription cycle, not per calendar month; cycle-end is derived downstream.
    #
    # Returns:
    #   overage_spend_cents:   Float   (sum of spendCents)
    #   included_spend_cents:  Float   (sum of includedSpendCents — pool allowance consumed)
    #   overall_spend_cents:   Float   (included + overage — derived, for reconciliation)
    #   fast_premium_requests: Integer
    #   billing_cycle_start:   String  (ISO8601)
    #   total_members:         Integer (from API — useful for seat count cross-check)
    def fetch_spend
      page                  = 1
      overage_spend         = 0.0
      included_spend        = 0.0
      fast_premium_requests = 0
      billing_cycle_start   = nil
      total_members         = nil
      total_pages           = nil

      loop do
        response = cursor_client.post("#{API_URL}/teams/spend") do |req|
          req.headers["Content-Type"] = "application/json"
          req.body = JSON.generate(page: page, pageSize: PAGE_SIZE)
        end
        raise_for_auth!(response, "/teams/spend")
        raise "Cursor /teams/spend returned HTTP #{response.status}" unless response.success?

        data          = JSON.parse(response.body)
        # Treat missing/zero totalPages as 1 so a new or empty team gets one valid iteration
        # rather than silently writing nil billing data to config.
        total_pages   ||= [ data["totalPages"].to_i, 1 ].max
        total_members ||= data["totalMembers"].to_i
        billing_cycle_start ||= epoch_ms_to_iso8601(data["subscriptionCycleStart"])

        Array(data["teamMemberSpend"]).each do |member|
          overage_spend         += member["spendCents"].to_f
          included_spend        += member["includedSpendCents"].to_f
          fast_premium_requests += member["fastPremiumRequests"].to_i
        end

        break if page >= total_pages

        page += 1
      end

      {
        overage_spend_cents:   overage_spend,
        included_spend_cents:  included_spend,
        overall_spend_cents:   included_spend + overage_spend,
        fast_premium_requests: fast_premium_requests,
        billing_cycle_start:   billing_cycle_start,
        total_members:         total_members
      }
    end

    # Per-UTC-day chargedCents from POST /teams/filtered-usage-events over [from, to] — the
    # vendor's own dating of the spend /teams/spend reports only as a lump (AIX-844).
    # Covers every event, including Cloud Agent runs that never reach our hook telemetry.
    # kind "Usage-based" is on-demand overage; every other kind is the included pool.
    #
    # Returns: { "2026-11-03" => { "included" => 28.38453, "overage" => 0.0 } } — string keys,
    # stored as-is in connector config. Days with no events are omitted.
    def fetch_daily_spend(from:, to: Time.current)
      page  = 1
      daily = Hash.new { |h, k| h[k] = { "included" => 0.0, "overage" => 0.0 } }

      loop do
        response = cursor_client.post("#{API_URL}/teams/filtered-usage-events") do |req|
          req.headers["Content-Type"] = "application/json"
          req.body = JSON.generate(startDate: epoch_ms(from), endDate: epoch_ms(to),
                                   page: page, pageSize: EVENTS_PAGE_SIZE)
        end
        raise_for_auth!(response, "/teams/filtered-usage-events")
        raise "Cursor /teams/filtered-usage-events returned HTTP #{response.status}" unless response.success?

        data = JSON.parse(response.body)
        Array(data["usageEvents"]).each do |event|
          next if event["timestamp"].blank?

          day = Time.at(event["timestamp"].to_i / 1000).utc.to_date.iso8601
          daily[day][event["kind"] == "Usage-based" ? "overage" : "included"] += event["chargedCents"].to_f
        end

        break unless data.dig("pagination", "hasNextPage")

        page += 1
      end

      daily.to_h { |day, cents| [ day, cents.transform_values { |c| c.round(6) } ] }
    end

    # /teams/spend has no date range — it only returns the open cycle — so closed cycles are
    # rebuilt from POST /teams/filtered-usage-events (AIX-886). chargedCents is the field
    # Cursor documents for reconciling with /teams/spend; kind "Usage-based" is on-demand
    # overage, every other kind ("Included in Business", ...) is the included pool.
    #
    # Cycles walk back from current_cycle_start in whole months, newest first. A cycle with no
    # events at all (team didn't exist yet, or past vendor retention) is skipped, not zeroed.
    #
    # Returns: [{ "billing_cycle_start", "included_spend_cents", "overage_spend_cents",
    #             "overall_spend_cents" }] — string keys, stored as-is in connector config.
    def fetch_closed_cycles(current_cycle_start:, count: CLOSED_CYCLE_BACKFILL)
      current = Time.iso8601(current_cycle_start).utc

      (1..count).filter_map do |n|
        fetch_cycle(cycle_start: current - n.months, cycle_end: current - (n - 1).months)
      end
    end

    # One closed cycle [cycle_start, cycle_end) in the fetch_closed_cycles entry shape, or nil
    # when it holds no events. Also used to finalize a cycle that just rolled over.
    def fetch_cycle(cycle_start:, cycle_end:)
      cycle_start = Time.iso8601(cycle_start.to_s).utc unless cycle_start.is_a?(Time)
      cycle_end   = Time.iso8601(cycle_end.to_s).utc unless cycle_end.is_a?(Time)
      totals      = sum_usage_events(cycle_start, cycle_end)
      return nil if totals.nil?

      {
        "billing_cycle_start"  => cycle_start.iso8601,
        "included_spend_cents" => totals[:included],
        "overage_spend_cents"  => totals[:overage],
        "overall_spend_cents"  => totals[:included] + totals[:overage]
      }
    end

    private

    def epoch_ms(time)
      (time.to_time.utc.to_f * 1000).to_i
    end

    # 401/403 mean the stored API key is invalid/revoked — deterministic and
    # non-retryable. Raise a typed error so the sync job can mark the connector in
    # error and discard instead of retrying a dead key into Rollbar (AIX-858).
    def raise_for_auth!(response, endpoint)
      return unless [ 401, 403 ].include?(response.status)

      raise Oauth::ConnectorAuthError, "Cursor #{endpoint} returned HTTP #{response.status} — invalid or unauthorised API key"
    end

    # Sums chargedCents over [cycle_start, cycle_end) — endDate is inclusive to the ms, hence -1.
    # Returns nil when the window holds no events.
    def sum_usage_events(cycle_start, cycle_end)
      page     = 1
      included = 0.0
      overage  = 0.0
      seen     = false

      loop do
        response = cursor_client.post("#{API_URL}/teams/filtered-usage-events") do |req|
          req.headers["Content-Type"] = "application/json"
          req.body = JSON.generate(
            startDate: cycle_start.to_i * 1000,
            endDate:   (cycle_end.to_i * 1000) - 1,
            page:      page,
            pageSize:  EVENTS_PAGE_SIZE
          )
        end
        raise_for_auth!(response, "/teams/filtered-usage-events")
        raise "Cursor /teams/filtered-usage-events returned HTTP #{response.status}" unless response.success?

        data = JSON.parse(response.body)
        Array(data["usageEvents"]).each do |event|
          seen = true
          cents = event["chargedCents"].to_f
          if event["kind"] == "Usage-based"
            overage += cents
          else
            included += cents
          end
        end

        break unless data.dig("pagination", "hasNextPage")

        page += 1
      end

      seen ? { included: included, overage: overage } : nil
    end

    # Memoised so test_connection and fetch_seats share one HTTP call per provider instance.
    def members_response
      @members_response ||= cursor_client.get("#{API_URL}/teams/members")
    end

    def cursor_client
      @cursor_client ||= Faraday.new do |conn|
        conn.headers["Authorization"] = "Basic #{Base64.strict_encode64("#{connector.access_token}:")}"
        conn.headers["Accept"]        = "application/json"
        conn.adapter Faraday.default_adapter
      end
    end

    def epoch_ms_to_iso8601(epoch_ms)
      return nil if epoch_ms.nil?

      Time.at(epoch_ms.to_f / 1000.0).utc.iso8601
    end
  end
end
