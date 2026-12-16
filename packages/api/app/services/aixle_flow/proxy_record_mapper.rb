# frozen_string_literal: true

module AixleFlow
  # One entry of Flow's proxy log (`aixle_flow.agent.service.name = aixle-flow-proxy`,
  # `event.name = aixle_flow.http_log`) -> a usage row (FLOW-358). Flow sends, at session
  # end, the proxy entries that kept a body (Flow docs/design/insights-otlp-relay.md §6);
  # `body.stringValue` is the entry's JSON line: ts, direction, host, path, url, method or
  # status_code, headers, content_length, body, body_encoding (text | base64), body_truncated.
  #
  # Only Grok's model replies count: they carry `usage.cost_in_usd_ticks` (10^10 ticks = $1),
  # the cost xAI charged, OAuth sessions included, which Grok's own telemetry lacks. Kiro's
  # entries are left to its transcript total and Codex's to its own telemetry: skipped by
  # design. A Grok reply is read the way Flow's GrokAdapter reads it: the hosts it tracks
  # (x.ai, grok.com and their subdomains), both wire formats (Chat Completions and the
  # Responses API), and counts matched by pattern, because a streamed reply is SSE frames and
  # the logged body may be a truncated tail. Input includes the cached tokens; they are
  # counted apart. Reasoning tokens are part of the output and only recorded.
  #
  # Nothing from the body but these counts, the model and the cost is kept.
  class ProxyRecordMapper < RawRecordMapper
    SERVICE_NAME = "aixle-flow-proxy"
    EVENT_NAME = "aixle_flow.http_log"
    GROK_AGENT = "grok"
    GROK_DOMAINS = %w[x.ai grok.com].freeze
    TICKS_PER_USD = BigDecimal("10000000000")
    MAX_BODY_BYTES = 20.megabytes

    USAGE_FIELD_ALIASES = {
      input: %w[prompt_tokens input_tokens],
      output: %w[completion_tokens output_tokens],
      cached: %w[cached_tokens cached_prompt_text_tokens],
      reasoning: %w[reasoning_tokens]
    }.freeze

    def call
      raise Invalid, "record is not an object" unless @record.is_a?(Hash)

      @attrs = OtlpAttributes.to_h(@record["attributes"])
      record_id = self.class.record_id(@attrs) || raise(Invalid, "#{DEDUP_KEY} missing")
      raise Skipped, "ignored_proxy_record" unless agent_type.to_s == GROK_AGENT

      entry = proxy_entry
      raise Skipped, "ignored_proxy_record" unless grok_reply?(entry)

      body = decoded_body(entry)
      usage = usage_counts(body)
      raise Skipped, "no_usage" if usage[:input].nil? && usage[:output].nil?

      build_row(record_id, params(entry, body, usage))
    end

    private

    def proxy_entry
      text = @record.dig("body", "stringValue")
      entry = text.is_a?(String) ? JSON.parse(text) : nil
      raise Invalid, "proxy entry is not a JSON object" unless entry.is_a?(Hash)

      entry
    rescue JSON::ParserError
      raise Invalid, "proxy entry is not a JSON object"
    end

    def grok_reply?(entry)
      entry["direction"] == "response" && tracked_host?(entry["host"]) &&
        (entry["status_code"].nil? || entry["status_code"].to_i.between?(200, 299))
    end

    # The host itself or a subdomain of a tracked domain; never a lookalike (phishx.ai).
    def tracked_host?(host)
      host = host.to_s.downcase
      host.present? && GROK_DOMAINS.any? { |domain| host == domain || host.end_with?(".#{domain}") }
    end

    def decoded_body(entry)
      body = entry["body"].to_s
      return "" if body.blank? || body.bytesize > MAX_BODY_BYTES

      entry["body_encoding"] == "base64" ? Base64.decode64(body).force_encoding(Encoding::UTF_8).scrub : body
    rescue ArgumentError
      ""
    end

    # The largest value of each count in the body: a stream repeats usage as it grows.
    def usage_counts(body)
      USAGE_FIELD_ALIASES.transform_values do |aliases|
        aliases.filter_map { |field| body[/"#{field}"\s*:\s*(\d+)/, 1]&.to_i }.max
      end
    end

    def params(entry, body, usage)
      cached = usage[:cached].to_i
      ticks = body[/"cost_in_usd_ticks"\s*:\s*(\d+)/, 1]

      {
        event_type: "api_request",
        model: body[/"model"\s*:\s*"([^"]{1,200})"/, 1],
        tokens_in: usage[:input] && [ usage[:input] - cached, 0 ].max,
        tokens_out: usage[:output],
        cache_read_tokens: usage[:cached] && cached,
        cost_usd: ticks && (BigDecimal(ticks) / TICKS_PER_USD),
        occurred_at: record_time(entry),
        metadata: {
          "proxy_host" => entry["host"].to_s.downcase,
          "proxy_endpoint" => entry["path"].to_s.split("?").first,
          "reasoning_output_tokens" => usage[:reasoning],
          "aixle_flow_log_name" => @attrs["aixle_flow.log.name"],
          "cost_reported" => !ticks.nil?
        }.compact
      }
    end

    def record_time(entry)
      nanos = Integer(@record["timeUnixNano"].to_s, exception: false)
      return Time.at(Rational(nanos, 1_000_000_000)).utc if nanos&.positive?

      Time.iso8601(entry["ts"].to_s)
    rescue ArgumentError
      raise Invalid, "record time is not a valid timestamp"
    end
  end
end
