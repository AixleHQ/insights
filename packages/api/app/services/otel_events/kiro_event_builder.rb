# frozen_string_literal: true

module OtelEvents
  class KiroEventBuilder < EventBuilder
    EVENT_TYPE_MAP = {
      "kiro_stop" => "api_request",
      "kiro_assistant_response" => "assistant_response",
      "kiro_user_prompt" => "user_prompt"
    }.freeze

    # Kiro bills in credits and reports no token counts. INTERIM (US 37 / A18): cost is a derived
    # estimate at the included-credit rate every paid tier charges. It overstates nothing covered
    # by the plan and understates overage until AIX-873 brings per-user overage counts; that
    # card replaces this rate. USD_PER_OVERAGE_CREDIT is the documented value 873 will apply.
    USD_PER_INCLUDED_CREDIT = 0.02
    USD_PER_OVERAGE_CREDIT = 0.04

    OTEL_SERVICE_NAMES = %w[kiro].freeze
    OTEL_EVENT_NAMES = EVENT_TYPE_MAP.keys.freeze
    OTEL_EVENT_NAME_PREFIXES = %w[kiro_ kiro.].freeze
    OTEL_PROVIDER_NAMES = %w[kiro].freeze

    REJECTED_ATTRIBUTE_KEYS = %w[
      user.email
      tool_input tool_output tool_response
      ingest_channel
      project_id
      user_id
    ].freeze

    private

    def build_event_params(record, attrs, organization, user, project_id, repository_id)
      event_name = attrs["event.name"]
      credits = attrs["kiro.credits"]&.to_f

      {
        organization_id: organization.id,
        user_id: user&.id,
        tool_name: "kiro",
        project_id: project_id,
        repository_id: repository_id,
        ingest_channel: "otlp",
        event_type: EVENT_TYPE_MAP.fetch(event_name, "other"),
        model: attrs["gen_ai.request.model"],
        duration_ms: attrs["kiro.turn_duration_ms"]&.to_i,
        cost_usd: credits && (credits * USD_PER_INCLUDED_CREDIT).round(6),
        occurred_at: otel_timestamp(record["timeUnixNano"]).iso8601,
        metadata: attrs.merge("otel_event_name" => event_name).compact
      }.compact
    end
  end
end
