# frozen_string_literal: true

module OtelEvents
  # xAI Grok CLI's own OTLP logs (FLOW-358): Claude Code's telemetry schema with the
  # `claude_code.` prefix renamed `grok_code.` (xai-org/grok-build, external/schema.rs v1,
  # public up to CLI 1.0.45; research in internal design notes).
  #
  # Usage is on `grok_code.api_request`: model, input_tokens, output_tokens,
  # cache_read_tokens, cache_creation_tokens, reasoning_tokens, duration_ms, and
  # cost_usd_micros only when xAI's server stamped a cost (API-key traffic; usually absent
  # under OAuth). Whether input_tokens includes the cached tokens is not documented; it is
  # read as given, like Claude Code's.
  #
  # On Flow's relay usage comes from Flow's proxy record of the same call instead
  # (AixleFlow::RawRecordMapper::ACTIVITY_ONLY_AGENTS strips it here), so a call is counted
  # once. Prompt and reply text (`prompt`, `response`) reach the risk scan as on /otel.
  #
  # The event name is the LogRecord `eventName` field (protojson), with an `event.name`
  # attribute as fallback.
  class GrokEventBuilder < EventBuilder
    PREFIX = "grok_code."

    EVENT_TYPE_MAP = {
      "api_request" => "api_request",
      "user_prompt" => "user_prompt",
      "assistant_response" => "assistant_response",
      "tool_result" => "tool_use",
      "tool_decision" => "tool_decision",
      "api_error" => "api_error",
      "mcp_server_connection" => "mcp_server_connection",
      "plugin_loaded" => "plugin_loaded",
      "skill_activated" => "skill_activated",
      "compaction" => "compaction",
      "subagent" => "subagent_completed"
    }.freeze

    OTEL_SERVICE_NAMES = %w[grok-cli].freeze
    OTEL_EVENT_NAME_PREFIXES = [ PREFIX ].freeze

    # Content and identity a Grok record can carry (OTEL_LOG_TOOL_DETAILS / _TOOL_CONTENT).
    REJECTED_ATTRIBUTE_KEYS = %w[
      user.email user.id user.account_uuid
      tool_input tool_output tool_parameters full_command error_message file_path
      ingest_channel project_id
    ].freeze

    MICROS_PER_USD = 1_000_000.0

    def self.event_name(record)
      attrs = flat_record_attributes(record)
      name = (record || {})["eventName"].presence || attrs["event.name"]
      name.to_s.delete_prefix(PREFIX).presence
    end

    def self.matches_otel_event_name?(event_name)
      event_name.present? && event_name.start_with?(PREFIX)
    end

    private

    def build_event_params(record, attrs, organization, user, project_id, repository_id)
      event_name = self.class.event_name(record)
      micros = attrs["cost_usd_micros"]

      {
        organization_id: organization.id,
        user_id: user&.id,
        tool_name: "grok",
        project_id: project_id,
        repository_id: repository_id,
        ingest_channel: "otlp",
        event_type: EVENT_TYPE_MAP.fetch(event_name.to_s, "other"),
        model: attrs["model"],
        tokens_in: attrs["input_tokens"]&.to_i,
        tokens_out: attrs["output_tokens"]&.to_i,
        cache_read_tokens: attrs["cache_read_tokens"]&.to_i,
        cache_write_tokens: attrs["cache_creation_tokens"]&.to_i,
        cost_usd: micros && (micros.to_f / MICROS_PER_USD).round(8),
        duration_ms: attrs["duration_ms"]&.to_i,
        occurred_at: otel_timestamp(record["timeUnixNano"]).iso8601,
        metadata: attrs.except("cost_usd_micros").merge("otel_event_name" => event_name && "#{PREFIX}#{event_name}").compact
      }.compact
    end
  end
end
