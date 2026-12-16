# frozen_string_literal: true

module Oauth
  class OpenrouterProvider < BaseProvider
    include OpenrouterModelHelper

    API_URL = "https://openrouter.ai"
    ACTIVITY_URL = "#{API_URL}/api/v1/activity"
    KEYS_URL = "#{API_URL}/api/v1/keys"

    MAX_RETRIES = 2
    BASE_RETRY_DELAY = 1.0
    MAX_KEY_PAGES = 100
    KEYS_PAGE_SIZE = 100

    # Matches an email embedded in a key name/label (e.g. "Dev Key [alice@corp.com]").
    KEY_NAME_EMAIL = /[\w.+-]+@[\w-]+\.[\w.-]+/

    # Fetches org-level activity aggregated by date/endpoint/model.
    # Returns one entry per date/endpoint/model combination.
    # Requires a Management API key stored in connector.access_token.
    # Raises on API errors so that the caller (reconcile_provider) can mark_error!
    # and surface the failure rather than silently leaving the connector in "testing" status.
    #
    # Activity rows carry no key or user dimension, so an unfiltered call can only ever be
    # pooled. When the keys API resolves the org's keys (AIX-830) we fetch per-key
    # (api_key_hash filter) so each row can be attributed to the key's owner. Falls back to the
    # unfiltered aggregate (honestly pooled) when the keys API is unavailable.
    #
    # Fetches one page per calendar day (per key) — sequential by design.
    def fetch_activity(start_date:, end_date:)
      return [] if end_date < start_date

      owners = api_key_owner_map
      dates = (start_date..end_date).to_a

      if owners.present?
        owners.flat_map do |api_key_hash, owner|
          dates.flat_map { |date| fetch_activity_for_date(date, api_key_hash:, owner:) }
        end
      else
        dates.flat_map { |date| fetch_activity_for_date(date) }
      end
    end

    # Resolves each org API key hash to its owner so pooled daily activity can be attributed
    # to a person (AIX-830). GET /api/v1/keys returns hash + name/label + creator_user_id;
    # the hash is the same value /activity?api_key_hash= filters by. Returns
    # { api_key_hash => { email:, external_user_id:, name: } }; {} on any failure (caller then
    # fetches the honestly-pooled aggregate). Needs a management key.
    def api_key_owner_map
      map = {}
      offset = 0
      pages_fetched = 0

      loop do
        uri = URI("#{KEYS_URL}?#{URI.encode_www_form(offset:)}")
        body = fetch_with_retry(uri)
        keys = body.fetch("data", [])
        pages_fetched += 1

        keys.each do |key|
          api_key_hash = key["hash"].presence
          next unless api_key_hash

          map[api_key_hash] = owner_from_key(key)
        end

        break if keys.size < KEYS_PAGE_SIZE
        break if pages_fetched >= MAX_KEY_PAGES

        offset += keys.size
      end

      map
    rescue StandardError => e
      Rails.logger.warn("[OpenrouterProvider] api_key_owner_map failed: #{e.message} — activity stays pooled")
      {}
    end

    def test_connection
      response = Faraday.get("#{API_URL}/api/v1/models") do |req|
        req.headers["Authorization"] = "Bearer #{connector.access_token}"
        req.headers["Accept"] = "application/json"
      end

      if response.success?
        { success: true }
      elsif response.status == 401 || response.status == 403
        { success: false, error: "Invalid API key" }
      else
        { success: false, error: "OpenRouter API error: #{response.status}" }
      end
    rescue Faraday::Error => e
      { success: false, error: "Connection error: #{e.message}" }
    end

    private

    def fetch_activity_for_date(date, api_key_hash: nil, owner: nil)
      query = { date: date.iso8601 }
      query[:api_key_hash] = api_key_hash if api_key_hash
      uri = URI("#{ACTIVITY_URL}?#{URI.encode_www_form(query)}")
      body = fetch_with_retry(uri)
      rows = body.fetch("data", [])

      rows.map do |row|
        model = row["model"]
        provider_slug = openrouter_provider_slug(row["provider_name"], model)
        canonical_model = openrouter_canonical_model(model, provider_slug)
        endpoint_id = row["endpoint_id"].presence ||
          "unknown-#{Digest::SHA1.hexdigest(row.to_json)[0, 8]}"

        # Per-key fetches share date/endpoint/model, so include the key hash in the id to keep
        # rows distinct. The endpoint_id is an endpoint identifier, never a user id.
        id_parts = [ "openrouter", date.iso8601, api_key_hash, endpoint_id, canonical_model || "unknown-model" ].compact

        {
          external_id: id_parts.join(":"),
          model: canonical_model,
          tokens_in: row["prompt_tokens"],
          tokens_out: row["completion_tokens"],
          cost_usd: row["usage"]&.to_f,
          occurred_at: date.end_of_day.utc,
          metadata: {
            provider: provider_slug,
            routed_model: model,
            model_permaslug: row["model_permaslug"],
            provider_name: row["provider_name"],
            endpoint_id: row["endpoint_id"],
            requests: row["requests"],
            reasoning_tokens: row["reasoning_tokens"],
            byok_usage_inference: row["byok_usage_inference"],
            aggregation_level: api_key_hash ? "daily_key_endpoint_model" : "daily_endpoint_model",
            synced_from: "activity_api",
            usage_date: date.iso8601,
            openrouter_api_key_hash: api_key_hash,
            **(owner || {})
          }.compact
        }
      end
    end

    # Derives an attributable owner from a key record (AIX-830). Prefers an email embedded in
    # the key name/label so CorrelationService binds the member directly; otherwise carries
    # creator_user_id as external_user_id so a UserToolAccount(openrouter_api, <id>) can bind it,
    # mirroring the Anthropic api_key_id fallback. Returns {} when neither is present (pooled).
    def owner_from_key(key)
      name = key["name"].presence || key["label"].presence
      email = name&.match(KEY_NAME_EMAIL)&.to_s&.downcase
      creator_user_id = key["creator_user_id"].presence

      owner = {}
      if email
        owner[:email] = email
      elsif creator_user_id
        owner[:external_user_id] = creator_user_id
      end
      owner[:openrouter_key_name] = name if name
      owner
    end

    def fetch_with_retry(uri)
      retries = 0
      loop do
        response = http_client.get(uri.to_s)
        if response.status == 429 && retries < MAX_RETRIES
          retries += 1
          # Intentional blocking sleep: MAX_RETRIES=2 caps total delay at 1 + 2 = 3 s.
          # Sidekiq's default thread pool (10 threads) absorbs this for typical sync volumes.
          sleep(BASE_RETRY_DELAY * (2**(retries - 1)))
          next
        end
        raise "HTTP #{response.status}: #{response.body}" unless response.success?

        return JSON.parse(response.body)
      end
    rescue Faraday::Error => e
      raise "Connection error: #{e.message}"
    end
  end
end
