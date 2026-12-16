# frozen_string_literal: true

module OtelEvents
  class GeminiCliEventBuilder < EventBuilder
    EVENT_TYPE_MAP = {
      "gemini_cli.api_response" => "api_request",
      "gemini_cli.api_request" => "transport",
      "gemini_cli.api_error" => "api_error",
      "gen_ai.client.inference.operation.details" => "semantic_duplicate",
      "gemini_cli.user_prompt" => "user_prompt",
      "gemini_cli.tool_call" => "tool_use",
      "gemini_cli.chat_compression" => "compaction",
      "gemini_cli.config" => "other",
      "gemini_cli.file_operation" => "edit",
      "gemini_cli.model_routing" => "model_routing",
      "end_session" => "other"
    }.freeze

    TOKEN_BEARING_EVENT_NAME = "gemini_cli.api_response"

    OTEL_SERVICE_NAMES = %w[gemini-cli].freeze
    OTEL_EVENT_NAME_PREFIXES = %w[gemini_cli.].freeze
    OTEL_EVENT_NAMES = EVENT_TYPE_MAP.keys.freeze

    REJECTED_ATTRIBUTE_KEYS = %w[
      user.email
      function_args
      mcp_server_name
      reasoning
      ingest_channel
      project_id
      user_id
    ].freeze

    private

    def build_event_params(record, attrs, organization, user, project_id, repository_id)
      event_name = attrs["event.name"]

      {
        organization_id: organization.id,
        user_id: user&.id,
        tool_name: "gemini_cli",
        project_id: project_id,
        repository_id: repository_id,
        ingest_channel: "otlp",
        event_type: EVENT_TYPE_MAP.fetch(event_name, "other"),
        model: attrs["model"],
        duration_ms: attrs["duration_ms"]&.to_i,
        occurred_at: gemini_timestamp(record, attrs).iso8601,
        metadata: metadata_for(attrs, event_name)
      }.compact.merge(token_params(event_name, attrs))
    end

    def token_params(event_name, attrs)
      return {} unless event_name == TOKEN_BEARING_EVENT_NAME

      tokens_in = attrs["input_token_count"]&.to_i
      cached = attrs["cached_content_token_count"].to_i

      params = {
        tokens_in: tokens_in,
        tokens_out: attrs["output_token_count"]&.to_i,
        cache_read_tokens: cached
      }.compact

      params[:base_input_tokens] = tokens_in - cached if tokens_in && cached.positive?
      params
    end

    # `response_text` (logPrompts on) is the API response as JSON — one object, or an array
    # of stream chunks — not the reply: the reply is its candidates' text parts, without
    # thought parts. It goes to the risk scan as assistant_text and never to metadata.
    # Read off the record itself: AIX-792 rejects `response_text` with the other content keys.
    def attribute_hash(record)
      attrs = super
      attrs.delete("response_text")
      reply = reply_text(self.class.flat_record_attributes(record)["response_text"])
      attrs["assistant_text"] = reply if reply
      attrs
    end

    def reply_text(response)
      return nil unless response.is_a?(String) && response.strip.present?

      chunks = Array.wrap(JSON.parse(response))
      text = chunks.flat_map do |chunk|
        candidate = chunk.is_a?(Hash) ? Array(chunk["candidates"]).first : nil
        parts = candidate.is_a?(Hash) ? candidate.dig("content", "parts") : nil
        Array(parts).filter_map { |part| part["text"] if part.is_a?(Hash) && part["text"].is_a?(String) && !part["thought"] }
      end.join
      text.strip.presence
    rescue JSON::ParserError
      nil
    end

    def gemini_timestamp(record, attrs)
      parsed = begin
        Time.iso8601(attrs["event.timestamp"].to_s)
      rescue ArgumentError, TypeError
        nil
      end
      return parsed if parsed

      nanos = record["observedTimeUnixNano"].presence || record["timeUnixNano"]
      otel_timestamp(nanos)
    end

    def metadata_for(attrs, event_name)
      metadata = attrs.merge("otel_event_name" => event_name)
      gemini_tool = metadata.delete("tool_name")
      metadata["gemini_tool_name"] = gemini_tool if gemini_tool.present?
      metadata.compact
    end
  end
end
