# frozen_string_literal: true

module Oauth
  class AnthropicProvider < BaseProvider
    API_URL = "https://api.anthropic.com"
    API_VERSION = "2023-06-01"
    USAGE_URL = "#{API_URL}/v1/organizations/usage_report/messages"
    SUMMARIES_URL = "#{API_URL}/v1/organizations/analytics/summaries"
    USERS_URL = "#{API_URL}/v1/organizations/users"
    API_KEYS_URL = "#{API_URL}/v1/organizations/api_keys"
    MAX_PAGES = 100
    ADMIN_KEY_PREFIX = "sk-ant-admin"

    # Structural GET-only constraint: all outbound requests go through this connection,
    # which exposes only #get, so write verbs in this file aren't usable.
    READ_ONLY_CONNECTION = Faraday.new(url: API_URL) do |f|
      f.headers["anthropic-version"] = API_VERSION
    end.freeze
    private_constant :READ_ONLY_CONNECTION

    # Fetches org-level usage aggregated by model/workspace/api_key per day. Grouped by
    # workspace_id and api_key_id (the API rejects the legacy workspace_name key with 400).
    # api_key_id is Anthropic's own key id, carried so the sync stamps it as
    # metadata.external_user_id and CorrelationService binds it via
    # UserToolAccount(anthropic_api, <api_key_id>) — only personal keys resolve, shared stay pooled.
    # tokens_in is uncached input only; cache_read/write are carried separately so pricing
    # charges them at cache rates (Anthropic cost is fully token-derived). Needs an Admin key.
    def fetch_usage(start_date:, end_date:)
      results = []
      page = nil
      pages_fetched = 0

      loop do
        response = READ_ONLY_CONNECTION.get(USAGE_URL) do |req|
          req.headers["x-api-key"] = connector.access_token
          req.params["starting_at"] = start_date.beginning_of_day.utc.iso8601
          req.params["ending_at"] = end_date.end_of_day.utc.iso8601
          req.params["bucket_width"] = "1d"
          req.params["group_by"] = %w[model workspace_id api_key_id]
          req.params["page"] = page if page
        end

        pages_fetched += 1

        unless response.success?
          raise_for_auth!(response.status)
          Rails.logger.warn("[AnthropicProvider] fetch_usage failed on page #{pages_fetched}: #{response.status}")
          return results.presence
        end

        body = JSON.parse(response.body)

        body["data"].each do |bucket|
          date = Time.parse(bucket["starting_at"])
          (bucket["results"] || []).each do |entry|
            cache_creation = entry["cache_creation"] || {}
            cache_write_tokens = cache_creation.sum { |k, v| k.end_with?("_tokens") ? v.to_i : 0 }
            cache_read_tokens = entry["cache_read_input_tokens"].to_i

            workspace = entry["workspace_id"].presence
            api_key_id = entry["api_key_id"].presence
            id_parts = [ "anthropic", workspace, api_key_id, entry["model"], date.to_date ].compact

            results << {
              external_id: id_parts.join("-"),
              model: entry["model"],
              workspace_id: workspace,
              api_key_id: api_key_id,
              tokens_in: entry["uncached_input_tokens"].to_i,
              tokens_out: entry["output_tokens"].to_i,
              cache_read_tokens: cache_read_tokens,
              cache_write_tokens: cache_write_tokens,
              occurred_at: date
            }
          end
        end

        break unless body["has_more"]
        break if pages_fetched >= MAX_PAGES

        page = body["next_page"]
      end

      results
    rescue Faraday::Error, JSON::ParserError => e
      Rails.logger.warn("[AnthropicProvider] fetch_usage error: #{e.message}")
      results.presence
    end

    # Maps each org API key id to the email of the member who created it, so usage grouped by
    # api_key_id (which carries no owner) attributes to a person (AIX-828): /api_keys gives
    # api_key_id -> created_by actor id, which joins to an email in /organizations/users. The
    # map feeds AiUsageSyncJob (stamps metadata.email). {} on any failure.
    def api_key_email_map
      owners = fetch_api_key_owners
      return {} if owners.blank?

      emails = fetch_user_emails
      return {} if emails.blank?

      owners.each_with_object({}) do |(api_key_id, actor_id), map|
        email = emails[actor_id]
        map[api_key_id] = email if email.present?
      end
    end

    # Org-wide seat summary from the Admin Analytics API (automated claude.ai seat counts;
    # there's no per-seat price from Anthropic — that's operator-entered). analytics/summaries
    # needs read:analytics; the common api:admin key lacks it (403), so we fall back to counting
    # members via /organizations/users (WAL §9b). Fallback leaves analytics-only fields nil
    # (SeatAdapter treats that as a no-op). Returns a hash, or nil on failure (skip, don't wipe).
    def fetch_seat_summary
      response = READ_ONLY_CONNECTION.get(SUMMARIES_URL) do |req|
        req.headers["x-api-key"] = connector.access_token
      end

      if response.success?
        body = JSON.parse(response.body)
        summary = body.is_a?(Hash) ? (body["data"] || body) : nil

        if summary.is_a?(Hash) && summary["assigned_seat_count"]
          Rails.logger.info("[AnthropicProvider] seat count from analytics/summaries")
          return {
            assigned_seat_count: summary["assigned_seat_count"],
            pending_invite_count: summary["pending_invite_count"],
            monthly_active_user_count: summary["monthly_active_user_count"]
          }
        end
      else
        Rails.logger.warn("[AnthropicProvider] fetch_seat_summary analytics failed: #{response.status} — falling back to /users")
      end

      member_count = fetch_member_count
      return nil if member_count.nil?

      Rails.logger.info("[AnthropicProvider] seat count from organizations/users fallback (#{member_count})")
      { assigned_seat_count: member_count, pending_invite_count: nil, monthly_active_user_count: nil }
    rescue Faraday::Error, JSON::ParserError => e
      Rails.logger.warn("[AnthropicProvider] fetch_seat_summary error: #{e.message}")
      nil
    end

    def test_connection
      # Admin keys are scoped to usage-reporting endpoints, not /v1/models.
      # Guard on format first — non-admin keys can return HTTP 200 with empty data
      # from the usage endpoint, which would silently pass the HTTP-status check.
      unless connector.access_token.to_s.start_with?(ADMIN_KEY_PREFIX)
        return { success: false, error: "Invalid API key — ensure you are using an Admin API key (#{ADMIN_KEY_PREFIX}-...)" }
      end

      # Validate by hitting the usage report endpoint with a minimal date range.
      response = READ_ONLY_CONNECTION.get(USAGE_URL) do |req|
        req.headers["x-api-key"] = connector.access_token
        req.params["starting_at"] = 1.day.ago.beginning_of_day.utc.iso8601
        req.params["ending_at"] = 1.day.ago.end_of_day.utc.iso8601
        req.params["bucket_width"] = "1d"
      end

      if response.success?
        { success: true }
      elsif response.status == 401 || response.status == 403
        { success: false, error: "Invalid API key — ensure you are using an Admin API key (#{ADMIN_KEY_PREFIX}-...)" }
      else
        { success: false, error: "Anthropic API error: #{response.status}" }
      end
    rescue Faraday::Error => e
      { success: false, error: "Connection error: #{e.message}" }
    end

    private

    # 401/403 = dead Admin key (deterministic, non-retryable). Raise a typed error so
    # AiUsageSyncJob marks the connector errored instead of retrying into Rollbar (AIX-858).
    def raise_for_auth!(status)
      return unless [ 401, 403 ].include?(status)

      raise Oauth::ConnectorAuthError, "Anthropic usage report returned HTTP #{status} — invalid or revoked Admin API key"
    end

    # Fallback seat-count source: total org members from /organizations/users (works under
    # api:admin, unlike analytics/summaries). Counts every member regardless of role (a member
    # consumes a seat). Paginates like #fetch_usage. Integer, or nil on failure.
    def fetch_member_count
      count = 0
      page = nil
      pages_fetched = 0

      loop do
        response = READ_ONLY_CONNECTION.get(USERS_URL) do |req|
          req.headers["x-api-key"] = connector.access_token
          req.params["limit"] = 1000
          req.params["page"] = page if page
        end

        pages_fetched += 1

        unless response.success?
          Rails.logger.warn("[AnthropicProvider] fetch_member_count failed on page #{pages_fetched}: #{response.status}")
          return nil
        end

        body = JSON.parse(response.body)
        count += (body["data"] || []).size

        break unless body["has_more"]
        break if pages_fetched >= MAX_PAGES

        page = body["next_page"]
      end

      count
    rescue Faraday::Error, JSON::ParserError => e
      Rails.logger.warn("[AnthropicProvider] fetch_member_count error: #{e.message}")
      nil
    end

    # api_key_id -> created_by actor id from /organizations/api_keys. Service keys (no
    # created_by) are skipped. Pagination is after_id/last_id (not page/next_page like usage),
    # per the Admin API. {} on failure.
    def fetch_api_key_owners
      owners = {}
      after_id = nil
      pages_fetched = 0

      loop do
        response = READ_ONLY_CONNECTION.get(API_KEYS_URL) do |req|
          req.headers["x-api-key"] = connector.access_token
          req.params["limit"] = 100
          req.params["after_id"] = after_id if after_id
        end

        pages_fetched += 1

        unless response.success?
          Rails.logger.warn("[AnthropicProvider] fetch_api_key_owners failed on page #{pages_fetched}: #{response.status}")
          return {}
        end

        body = JSON.parse(response.body)
        batch = body["data"] || []
        batch.each do |key|
          actor_id = key.dig("created_by", "id").presence
          owners[key["id"]] = actor_id if key["id"].present? && actor_id
        end

        break unless body["has_more"] && batch.any?
        break if pages_fetched >= MAX_PAGES

        after_id = body["last_id"].presence || batch.last["id"]
      end

      owners
    rescue Faraday::Error, JSON::ParserError => e
      Rails.logger.warn("[AnthropicProvider] fetch_api_key_owners error: #{e.message}")
      {}
    end

    # actor/member id -> email from /organizations/users. Same paginator as
    # fetch_member_count (page/next_page). Members with no email are skipped. {} on failure.
    def fetch_user_emails
      emails = {}
      page = nil
      pages_fetched = 0

      loop do
        response = READ_ONLY_CONNECTION.get(USERS_URL) do |req|
          req.headers["x-api-key"] = connector.access_token
          req.params["limit"] = 1000
          req.params["page"] = page if page
        end

        pages_fetched += 1

        unless response.success?
          Rails.logger.warn("[AnthropicProvider] fetch_user_emails failed on page #{pages_fetched}: #{response.status}")
          return {}
        end

        body = JSON.parse(response.body)
        (body["data"] || []).each do |user|
          emails[user["id"]] = user["email"] if user["id"].present? && user["email"].present?
        end

        break unless body["has_more"]
        break if pages_fetched >= MAX_PAGES

        page = body["next_page"]
      end

      emails
    rescue Faraday::Error, JSON::ParserError => e
      Rails.logger.warn("[AnthropicProvider] fetch_user_emails error: #{e.message}")
      {}
    end
  end
end
