# frozen_string_literal: true

module OtelEvents
  # Google Antigravity CLI lifecycle hooks, relayed by Aixle Flow (FLOW-358). Antigravity
  # exports no OTLP of its own; Flow's hook script posts one log record per hook event:
  # resource service.name `antigravity-cli`, scope `aixle_flow.hooks`, `event.name` = the
  # hook name, body = the hook's JSON exactly as the CLI wrote it (antigravity.google/docs/hooks).
  #
  # Every payload: conversationId, modelName, lastUserInput (the prompt), hookEventName
  # (since 1.5.4), cwd, workspacePaths, transcriptPath. PreInvocation/PostInvocation:
  # invocationNum (from 0). PreToolUse/PostToolUse: toolCall{id,name,args}, stepIdx;
  # PostToolUse also error and result. Stop: terminationReason.
  #
  # ACTIVITY ONLY: hooks carry no tokens or model output. Usage comes from Flow's transcript
  # record of the session (PLANNER_RESPONSE lines). Rows:
  #   - the first PreInvocation of a turn (invocationNum 0) -> user_prompt; lastUserInput
  #     goes to the risk scan, never to metadata;
  #   - PostToolUse -> tool_use with the tool name and whether it failed (no args, result
  #     or error text);
  #   - everything else -> other, which carries no usage and is skipped by design.
  class AntigravityEventBuilder < EventBuilder
    OTEL_SERVICE_NAMES = %w[antigravity-cli].freeze

    HOOK_EVENTS = %w[SessionStart PreInvocation PostInvocation PreToolUse PostToolUse Stop].freeze
    MAX_TOOL_NAME = 128

    def call(record, organization:, user:, project_id:, repository_id: nil)
      result = super
      payload = hook_payload(record)
      prompt = payload["lastUserInput"]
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
        tool_name: "antigravity",
        project_id: project_id,
        repository_id: repository_id,
        ingest_channel: "otlp",
        event_type: event_type(hook, payload),
        model: string(payload["modelName"]),
        occurred_at: otel_timestamp(record["timeUnixNano"]).iso8601,
        metadata: hook_metadata(attrs, hook, payload)
      }.compact
    end

    def hook_name(attrs, payload)
      name = attrs["event.name"].presence || payload["hookEventName"]
      name.to_s if HOOK_EVENTS.include?(name.to_s)
    end

    def event_type(hook, payload)
      case hook
      when "PreInvocation" then payload["invocationNum"].to_i.zero? && payload.key?("invocationNum") ? "user_prompt" : "other"
      when "PostToolUse" then "tool_use"
      else "other"
      end
    end

    # Ids, counters and names only: the payload's prompt, tool arguments, result, error
    # text and paths never reach metadata.
    def hook_metadata(attrs, hook, payload)
      tool_call = payload["toolCall"].is_a?(Hash) ? payload["toolCall"] : {}
      {
        "otel_event_name" => hook,
        "antigravity_conversation_id" => string(payload["conversationId"]),
        "antigravity_invocation_num" => integer(payload["invocationNum"]),
        "antigravity_step_idx" => integer(payload["stepIdx"]),
        "tool_name" => string(tool_call["name"])&.truncate(MAX_TOOL_NAME, omission: ""),
        "tool_call_id" => string(tool_call["id"]),
        "tool_failed" => (hook == "PostToolUse" ? payload["error"].to_s.strip.present? : nil),
        "antigravity_termination_reason" => string(payload["terminationReason"])
      }.merge(attrs.slice("event.name")).compact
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

    def integer(value)
      Integer(value.to_s, exception: false)
    end
  end
end
