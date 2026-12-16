# frozen_string_literal: true

module Oauth
  class OpenaiProvider < BaseProvider
    API_URL = "https://api.openai.com"
    USAGE_URL = "#{API_URL}/v1/organization/usage/completions"
    COSTS_URL = "#{API_URL}/v1/organization/costs"
    ADMIN_KEY_PREFIX = "sk-admin-"
    MAX_ERROR_MESSAGE_LENGTH = 300
    MAX_PAGES = 100
    USAGE_LIMIT_PER_PAGE = 31

    # GET-only structural constraint: all requests go through READ_ONLY_CONNECTION (only #get).
    READ_ONLY_CONNECTION = Faraday.new(url: API_URL).freeze
    private_constant :READ_ONLY_CONNECTION

    # Fetches org-level usage aggregated by model/user/project per day. user_id/project_id are
    # OpenAI's own ids: user_id rides as metadata.external_user_id so CorrelationService binds it
    # via UserToolAccount(openai_api, <id>); project_id maps to a Project via ProjectSetting.
    # Needs an Org Admin key.
    def fetch_usage(start_date:, end_date:)
      results = []
      base_params = {
        "start_time"   => start_date.beginning_of_day.utc.to_i,
        "end_time"     => (end_date + 1.day).beginning_of_day.utc.to_i,
        "bucket_width" => "1d",
        "limit"        => USAGE_LIMIT_PER_PAGE
      }.merge(indexed_group_by(%w[model user_id project_id]))

      completed = paginate_request(url: USAGE_URL, base_params:) do |body|
        (body["data"] || []).each do |bucket|
          date = Time.at(bucket["start_time"]).utc
          (bucket["results"] || []).each do |entry|
            model = entry["model"].presence
            next unless model

            openai_user_id    = entry["user_id"].presence
            openai_project_id = entry["project_id"].presence

            results << {
              external_id: external_id_for(openai_project_id, openai_user_id, model, date.to_date),
              model:       model,
              openai_user_id:    openai_user_id,
              openai_project_id: openai_project_id,
              tokens_in:   entry["input_tokens"].to_i,
              tokens_out:  entry["output_tokens"].to_i,
              cache_read_tokens: entry["input_cached_tokens"].to_i,
              occurred_at: date
            }
          end
        end
      end

      # Return nil on transport/parse failure so the job skips without updating connector status.
      # On success (including empty windows), return results as-is.
      completed ? results : results.presence
    end

    # Fetches org-level billed costs aggregated by model, user, and project per day.
    # Returns a Hash keyed by [model, openai_user_id, openai_project_id, date] => cost_usd (Float).
    # Raises Oauth::PermissionDeniedError on 403. Returns a partial hash on other failures.
    def fetch_costs(start_date:, end_date:)
      costs = {}
      base_params = {
        "start_time"   => start_date.beginning_of_day.utc.to_i,
        "end_time"     => (end_date + 1.day).beginning_of_day.utc.to_i,
        "bucket_width" => "1d",
        "limit"        => USAGE_LIMIT_PER_PAGE
      }.merge(indexed_group_by(%w[line_item user_id project_id]))

      paginate_request(url: COSTS_URL, base_params:) do |body|
        (body["data"] || []).each do |bucket|
          date = Time.at(bucket["start_time"]).utc.to_date
          (bucket["results"] || []).each do |entry|
            # The costs endpoint groups by line_item, finer than model (one model yields
            # "gpt-4o, input", "gpt-4o, output", …). Normalize to the bare model so sub-items
            # sum back to a per-model cost matching the usage side's key.
            raw_model = entry["model"].presence || entry["line_item"].presence
            next unless raw_model

            model  = raw_model.delete_prefix("model-").split(",").first.to_s.strip
            next if model.empty?

            amount = entry.dig("amount", "value")
            next unless amount

            currency = entry.dig("amount", "currency").to_s.downcase
            unless currency == "usd"
              Rails.logger.warn("[OpenaiProvider] fetch_costs: unexpected currency #{currency} for #{model} on #{date} — skipping")
              next
            end

            key = [ model, entry["user_id"].presence, entry["project_id"].presence, date ]
            costs[key] = costs[key].to_f + amount.to_f
          end
        end
      end

      # Always return the costs hash — empty or partial is valid; callers fall back to
      # ModelPricingService for entries without a matching cost bucket.
      costs
    end

    def test_connection
      # Guard on format first so the "wrong key type" hint is only shown when it is actually true.
      unless connector.access_token.to_s.start_with?(ADMIN_KEY_PREFIX)
        return { success: false, error: "Invalid API key — ensure you are using an Org Admin API key (#{ADMIN_KEY_PREFIX}...)" }
      end

      # Org Admin keys (sk-admin-...) are scoped to usage/billing endpoints, not /v1/models.
      # Validate by hitting the usage endpoint with a minimal time window.
      response = READ_ONLY_CONNECTION.get(USAGE_URL) do |req|
        req.headers["Authorization"] = "Bearer #{connector.access_token}"
        req.params["start_time"] = 1.day.ago.beginning_of_day.utc.to_i
        req.params["end_time"] = Time.current.utc.to_i
        req.params["bucket_width"] = "1d"
        req.params["limit"] = 1
      end

      return { success: true } if response.success?

      # The key already has the admin prefix here, so pass on OpenAI's own reason
      # (revoked key, wrong org, missing api.usage.read scope, ...).
      reason = upstream_error_message(response)
      error =
        case response.status
        when 401
          "OpenAI rejected the API key (401)#{": #{reason}" if reason}. Check that the key is active and was copied in full."
        when 403
          "OpenAI denied access to the organization usage API (403)#{": #{reason}" if reason}. " \
            "Check that the key belongs to this organization and has read access to Usage."
        else
          "OpenAI API error: #{response.status}#{": #{reason}" if reason}"
        end
      { success: false, error: error }
    rescue Faraday::Error => e
      { success: false, error: "Connection error: #{e.message}" }
    end

    private

    # OpenAI error bodies look like {"error":{"message":"...","type":"...","code":"..."}};
    # some endpoints return {"error":"..."}. Returns nil when there is nothing readable.
    # The submitted key is redacted in case the upstream message echoes it.
    def upstream_error_message(response)
      error = JSON.parse(response.body.to_s)["error"]
      message = error.is_a?(Hash) ? error["message"] : error
      return nil unless message.is_a?(String) && message.present?

      token = connector.access_token.to_s
      message = message.gsub(token, "[REDACTED]") if token.present?
      message.squish.truncate(MAX_ERROR_MESSAGE_LENGTH)
    rescue JSON::ParserError, TypeError
      nil
    end

    # OpenAI's admin API rejects the repeated group_by[]=a&group_by[]=b form Faraday emits from
    # an array (invalid group_by[][]). It needs explicit indices group_by[0]=a&group_by[1]=b.
    def indexed_group_by(dimensions)
      dimensions.each_with_index.to_h { |dim, i| [ "group_by[#{i}]", dim ] }
    end

    # Idempotency key at the fetched grain (project x user x model x day). nil dimensions are
    # dropped so an org with no project/user split still gets a stable "openai-<model>-<date>"
    # key. Mirrors AnthropicProvider's workspace-scoped external_id.
    def external_id_for(project_id, user_id, model, date)
      [ "openai", project_id, user_id, model, date ].compact.join("-")
    end

    # Handles cursor pagination for the OpenAI admin API.
    # Yields each page's parsed body to the block for accumulation.
    # Returns true on clean completion, false on transport/parse failure.
    # Raises Oauth::PermissionDeniedError on 403 — intentionally not caught here.
    def paginate_request(url:, base_params:)
      page          = nil
      pages_fetched = 0
      endpoint      = url.split("/").last(2).join("/")

      loop do
        response = READ_ONLY_CONNECTION.get(url) do |req|
          req.headers["Authorization"] = "Bearer #{connector.access_token}"
          base_params.each { |k, v| req.params[k] = v }
          req.params["page"] = page if page
        end

        pages_fetched += 1

        unless response.success?
          if response.status == 403
            reason = upstream_error_message(response)
            raise PermissionDeniedError, "OpenAI admin key lacks permissions (403)#{": #{reason}" if reason}"
          end
          raise Oauth::ConnectorAuthError,
            "OpenAI #{endpoint} returned HTTP 401 — invalid or revoked admin key" if response.status == 401
          Rails.logger.warn("[OpenaiProvider] #{endpoint} failed on page #{pages_fetched}: #{response.status}")
          return false
        end

        body = JSON.parse(response.body)
        yield body

        break unless body["has_more"]

        if pages_fetched >= MAX_PAGES
          Rails.logger.warn("[OpenaiProvider] #{endpoint} reached MAX_PAGES (#{MAX_PAGES}); remaining data will be picked up on next sync")
          break
        end

        page = body["next_page"]
      end

      true
    rescue Faraday::Error, JSON::ParserError => e
      Rails.logger.warn("[OpenaiProvider] #{endpoint} error: #{e.message}")
      false
    end
  end
end
