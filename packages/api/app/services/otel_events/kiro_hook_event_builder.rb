# frozen_string_literal: true

module OtelEvents
  # Kiro CLI lifecycle hooks, relayed by Aixle Flow (FLOW-358 task 10). Kiro exports only
  # credit metrics; Flow installs a global hooks file (~/.kiro/hooks/aixle-telemetry.json,
  # triggers SessionStart, UserPromptSubmit, PreToolUse, PostToolUse, Stop, SessionEnd) whose
  # script posts one log record per event: resource service.name `kiro-cli`, scope
  # `aixle_flow.hooks`, `event.name` = the trigger, body = the event JSON as Kiro wrote it.
  #
  # Payload (kiro.dev/docs/hooks, CLI 2.x agent hooks, Kiro IDE captures): hook_event_name
  # (PascalCase in V3, camelCase before), cwd, session_id; UserPromptSubmit: prompt;
  # Pre/PostToolUse: tool_name, tool_input; PostToolUse: tool_response (object with
  # `success`, or a string). Stop carries no reply (none seen on staging 2026-12-07):
  # Kiro's replies come from its transcript (TranscriptRecordMapper, task 10).
  #
  # ACTIVITY ONLY: no model, tokens or credits (cost comes from Flow's Kiro transcript,
  # TranscriptRecordMapper). Rows:
  #   - UserPromptSubmit -> user_prompt; the prompt goes to the risk scan, never to metadata;
  #   - PostToolUse -> tool_use with the tool name and whether it failed (no input or result);
  #   - everything else -> other, which carries no usage and is skipped by design.
  class KiroHookEventBuilder < EventBuilder
    OTEL_SERVICE_NAMES = %w[kiro-cli].freeze

    HOOK_EVENTS = {
      "sessionstart" => "SessionStart", "agentspawn" => "SessionStart",
      "userpromptsubmit" => "UserPromptSubmit",
      "pretooluse" => "PreToolUse", "posttooluse" => "PostToolUse",
      "stop" => "Stop", "sessionend" => "SessionEnd"
    }.freeze
    MAX_TOOL_NAME = 128

    def call(record, organization:, user:, project_id:, repository_id: nil)
      result = super
      payload = hook_payload(record)
      prompt = payload["prompt"]
      if result[:event_params][:event_type] == "user_prompt" && prompt.is_a?(String) && prompt.strip.present?
        result[:attrs] = result[:attrs].merge("prompt_text" => prompt)
      end
      result
    end

    private

    def build_event_params(record, attrs, organization, user, project_id, repository_id)
      payload = hook_payload(record)
      hook = hook_name(attrs, payload)

      {
        organization_id: organization.id,
        user_id: user&.id,
        tool_name: "kiro",
        project_id: project_id,
        repository_id: repository_id,
        ingest_channel: "otlp",
        event_type: event_type(hook, payload),
        occurred_at: otel_timestamp(record["timeUnixNano"]).iso8601,
        metadata: hook_metadata(attrs, hook, payload)
      }.compact
    end

    def hook_name(attrs, payload)
      name = attrs["event.name"].presence || payload["hook_event_name"]
      HOOK_EVENTS[name.to_s.downcase]
    end

    def event_type(hook, payload)
      case hook
      when "UserPromptSubmit" then "user_prompt"
      when "PostToolUse" then "tool_use"
      else "other"
      end
    end

    # Ids and names only: the prompt, tool input and result and cwd never reach metadata.
    def hook_metadata(attrs, hook, payload)
      {
        "otel_event_name" => hook,
        "kiro_session_id" => string(payload["session_id"]),
        "tool_name" => (string(payload["tool_name"])&.truncate(MAX_TOOL_NAME, omission: "") if hook&.end_with?("ToolUse")),
        "tool_failed" => (hook == "PostToolUse" ? tool_failed(payload["tool_response"]) : nil)
      }.merge(attrs.slice("event.name")).compact
    end

    def tool_failed(response)
      return nil unless response.is_a?(Hash) && [ true, false ].include?(response["success"])

      !response["success"]
    end

    def hook_payload(record)
      body = record.is_a?(Hash) ? record["body"] : nil
      text = body.is_a?(Hash) ? body["stringValue"] : body
      parsed = text.is_a?(String) ? JSON.parse(text) : nil
      parsed.is_a?(Hash) ? parsed : {}
    rescue JSON::ParserError
      {}
    end

    def string(value)
      value.is_a?(String) && value.strip.present? ? value.strip : nil
    end
  end
end
