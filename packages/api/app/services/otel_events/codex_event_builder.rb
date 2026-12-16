# frozen_string_literal: true

module OtelEvents
  class CodexEventBuilder < EventBuilder
    EVENT_TYPE_MAP = {
      "codex.sse_event" => "api_request",
      "codex.user_prompt" => "user_prompt",
      "codex.tool_result" => "tool_use",
      "codex.tool_decision" => "tool_decision",
      "codex.conversation_starts" => "other",
      "codex.startup_phase" => "startup_phase",
      "codex.turn_ttft" => "turn_ttft",
      "codex.api_request" => "transport",
      "codex.websocket_connect" => "transport",
      "codex.websocket_request" => "transport"
    }.freeze

    TRANSPORT_EVENT_NAMES = %w[
      codex.api_request codex.websocket_connect codex.websocket_request
    ].freeze

    TOKEN_BEARING_EVENT_KIND = "response.completed"

    OTEL_SERVICE_NAMES = %w[codex codex_exec codex_tui codex_mcp].freeze
    OTEL_EVENT_NAMES = EVENT_TYPE_MAP.keys.freeze
    OTEL_EVENT_NAME_PREFIXES = %w[codex.].freeze

    REJECTED_ATTRIBUTE_KEYS = %w[
      user.email
      arguments output
      agent_name mcp_server mcp_server_origin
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
        tool_name: "codex",
        project_id: project_id,
        repository_id: repository_id,
        ingest_channel: "otlp",
        event_type: event_type_for(event_name, attrs),
        model: attrs["model"],
        duration_ms: attrs["duration_ms"]&.to_i,
        occurred_at: codex_timestamp(record, attrs).iso8601,
        metadata: metadata_for(attrs, event_name)
      }.compact.merge(token_params(event_name, attrs))
    end

    # Prompts Codex writes itself and logs as codex.user_prompt (FLOW-358 task 10, seen on
    # staging): the TUI names a thread with a temporary gpt-5.6-luna turn whose prompt
    # starts with these instructions (codex-rs/tui/src/app/thread_title.rs). Its call's
    # usage is real and stays (codex.sse_event); the prompt is not the user's, so it is
    # neither a user_prompt nor scanned.
    INTERNAL_PROMPT_PREFIXES = {
      "Generate a concise, single-line task title of at most" => "thread_title"
    }.freeze

    def attribute_hash(record)
      attrs = super
      prompt = attrs["prompt_text"]
      kind = prompt.is_a?(String) && INTERNAL_PROMPT_PREFIXES.find { |prefix, _| prompt.lstrip.start_with?(prefix) }&.last
      return attrs unless kind

      attrs.except("prompt_text").merge("codex_internal_prompt" => kind)
    end

    def event_type_for(event_name, attrs)
      if TRANSPORT_EVENT_NAMES.include?(event_name) && attrs["success"].to_s == "false"
        return "api_error"
      end
      return "other" if event_name == "codex.user_prompt" && attrs["codex_internal_prompt"]

      EVENT_TYPE_MAP.fetch(event_name, "other")
    end

    def token_params(event_name, attrs)
      return {} unless event_name == "codex.sse_event"
      return {} unless attrs["event.kind"] == TOKEN_BEARING_EVENT_KIND

      tokens_in = attrs["input_token_count"]&.to_i
      cached = attrs["cached_token_count"].to_i

      params = {
        tokens_in: tokens_in,
        tokens_out: attrs["output_token_count"]&.to_i,
        cache_read_tokens: cached,
        cache_write_tokens: attrs["cache_write_token_count"]&.to_i
      }.compact

      params[:base_input_tokens] = tokens_in - cached if tokens_in && cached.positive?
      params
    end

    def codex_timestamp(record, attrs)
      parsed = Time.iso8601(attrs["event.timestamp"].to_s) rescue nil
      return parsed if parsed

      nanos = record["observedTimeUnixNano"].presence || record["timeUnixNano"]
      otel_timestamp(nanos)
    end

    def metadata_for(attrs, event_name)
      metadata = attrs.merge("otel_event_name" => event_name)
      codex_tool = metadata.delete("tool_name")
      metadata["codex_tool_name"] = codex_tool if codex_tool.present?
      metadata.compact
    end
  end
end
