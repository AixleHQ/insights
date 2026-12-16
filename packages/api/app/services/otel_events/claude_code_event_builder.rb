# frozen_string_literal: true

module OtelEvents
  class ClaudeCodeEventBuilder < EventBuilder
    EVENT_TYPE_MAP = {
      "api_request" => "api_request",
      "user_prompt" => "user_prompt",
      "assistant_response" => "assistant_response",
      "tool_result" => "tool_use",
      "tool_decision" => "tool_decision",
      "mcp_server_connection" => "mcp_server_connection",
      "auth" => "other",
      "permission_mode_changed" => "other",
      "api_error" => "api_error",
      "internal_error" => "other",
      "plugin_installed" => "other",
      "plugin_loaded" => "plugin_loaded",
      "hook_registered" => "hook_registered",
      "subagent_completed" => "subagent_completed",
      "api_retries_exhausted" => "api_retries_exhausted",
      "compaction" => "compaction",
      "hook_execution_start" => "hook_execution_start",
      "hook_execution_complete" => "hook_execution_complete",
      "retention_sweep" => "retention_sweep",
      "skill_activated" => "skill_activated"
    }.freeze

    OTEL_SERVICE_NAMES = %w[claude-code claude_code].freeze
    OTEL_EVENT_NAMES = EVENT_TYPE_MAP.keys.freeze
    OTEL_EVENT_NAME_PREFIXES = %w[claude_code.].freeze

    REJECTED_ATTRIBUTE_KEYS = %w[
      user.email
      bash_command full_command file_path git_commit_id
      tool_input tool_parameters
      body body_ref request_body response_body
      ingest_channel
      project_id
      user_id
    ].freeze

    REJECTED_ATTRIBUTE_KEY_PREFIXES = %w[
      tool_parameters.
      tool_input.
    ].freeze

    private

    def build_event_params(record, attrs, organization, user, project_id, repository_id)
      event_name = attrs["event.name"]

      {
        organization_id: organization.id,
        user_id: user&.id,
        tool_name: "claude_code",
        project_id: project_id,
        repository_id: repository_id,
        ingest_channel: "otlp",
        event_type: EVENT_TYPE_MAP.fetch(event_name, "other"),
        model: attrs["model"],
        tokens_in: attrs["input_tokens"]&.to_i,
        tokens_out: attrs["output_tokens"]&.to_i,
        cache_read_tokens: attrs["cache_read_tokens"]&.to_i,
        cache_write_tokens: attrs["cache_creation_tokens"]&.to_i,
        cost_usd: attrs["cost_usd"]&.to_f,
        duration_ms: attrs["duration_ms"]&.to_i,
        occurred_at: otel_timestamp(record["timeUnixNano"]).iso8601,
        metadata: attrs.merge("otel_event_name" => event_name).compact
      }.compact
    end
  end
end
