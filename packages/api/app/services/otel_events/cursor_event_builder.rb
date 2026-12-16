# frozen_string_literal: true

module OtelEvents
  class CursorEventBuilder < EventBuilder
    EVENT_TYPE_MAP = {
      "cursor_stop" => "api_request",
      "cursor_before_submit_prompt" => "user_prompt",
      "cursor_after_agent_response" => "assistant_response"
    }.freeze

    OTEL_SERVICE_NAMES = %w[cursor].freeze
    OTEL_EVENT_NAMES = EVENT_TYPE_MAP.keys.freeze
    OTEL_EVENT_NAME_PREFIXES = %w[cursor_ cursor.].freeze
    OTEL_PROVIDER_NAMES = %w[cursor].freeze

    REJECTED_ATTRIBUTE_KEYS = %w[
      user.email
      tool_input tool_output command file_path content agent_message error_message text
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
        tool_name: "cursor",
        project_id: project_id,
        repository_id: repository_id,
        ingest_channel: "otlp",
        event_type: EVENT_TYPE_MAP.fetch(event_name, "other"),
        model: attrs["gen_ai.request.model"],
        tokens_in: attrs["input_tokens"]&.to_i,
        tokens_out: attrs["output_tokens"]&.to_i,
        cache_read_tokens: attrs["cursor.cache_read_tokens"]&.to_i,
        cache_write_tokens: attrs["cursor.cache_write_tokens"]&.to_i,
        duration_ms: attrs["duration_ms"]&.to_i,
        occurred_at: otel_timestamp(record["timeUnixNano"]).iso8601,
        metadata: attrs.merge("otel_event_name" => event_name).compact
      }.compact
    end
  end
end
