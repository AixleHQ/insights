# frozen_string_literal: true

require "rails_helper"

RSpec.describe OtelEvents::AntigravityEventBuilder do
  subject(:builder) { described_class.new(resource_attributes: { "service.name" => "antigravity-cli" }) }

  let(:organization) { create(:organization) }
  let(:base) do
    { "conversationId" => "conv-1", "modelName" => "gemini-3-pro", "lastUserInput" => "fix the login bug",
      "cwd" => "/home/agent/repo", "workspacePaths" => [ "/home/agent/repo" ], "transcriptPath" => "/x/transcript.jsonl" }
  end

  # Flow's hook script: event.name attribute = the hook, body = the hook JSON as written.
  def hook(name, payload = {}, with_event_name: true)
    attrs = with_event_name ? [ { "key" => "event.name", "value" => { "stringValue" => name } } ] : []
    { "timeUnixNano" => (Time.current.to_r * 1_000_000_000).to_i.to_s, "attributes" => attrs,
      "body" => { "stringValue" => base.merge(payload).to_json } }
  end

  def build(rec)
    builder.call(rec, organization: organization, user: nil, project_id: nil)
  end

  it "is detected by Antigravity's service name" do
    expect(OtelEvents::EventBuilder.detect_builder_class(resource_attributes: { "service.name" => "antigravity-cli" }))
      .to eq(described_class)
  end

  it "makes the first invocation of a turn the prompt, scanned but not stored" do
    result = build(hook("PreInvocation", { "invocationNum" => 0, "initialNumSteps" => 0 }))

    expect(result[:event_params]).to include(tool_name: "antigravity", event_type: "user_prompt", model: "gemini-3-pro")
    expect(result[:attrs]).to include("prompt_text" => "fix the login bug")
    expect(result[:event_params][:metadata]).to include("antigravity_conversation_id" => "conv-1", "antigravity_invocation_num" => 0)
    expect(result[:event_params][:metadata].to_json).not_to include("fix the login bug", "/home/agent")
  end

  it "keeps later invocations as other (no prompt repeated)" do
    result = build(hook("PreInvocation", { "invocationNum" => 2 }))

    expect(result[:event_params][:event_type]).to eq("other")
    expect(result[:attrs]).not_to have_key("prompt_text")
  end

  it "records a finished tool call by name and outcome, without arguments, result or error text" do
    payload = { "toolCall" => { "id" => "tc-1", "name" => "run_command", "args" => { "command" => "rm -rf /" } },
                "stepIdx" => 3, "error" => "permission denied: secret", "result" => "output with secret" }
    params = build(hook("PostToolUse", payload))[:event_params]

    expect(params[:event_type]).to eq("tool_use")
    expect(params[:metadata]).to include("tool_name" => "run_command", "tool_call_id" => "tc-1", "tool_failed" => true,
                                         "antigravity_step_idx" => 3)
    expect(params[:metadata].to_json).not_to include("rm -rf", "secret")
  end

  it "reads hookEventName when Flow's event.name is missing, and survives a bad body" do
    rec = hook("PostToolUse", { "hookEventName" => "PostToolUse", "toolCall" => { "name" => "view_file" } }, with_event_name: false)
    expect(build(rec)[:event_params][:event_type]).to eq("tool_use")

    broken = hook("Stop").merge("body" => { "stringValue" => "{not json" })
    expect(build(broken)[:event_params]).to include(event_type: "other")
  end

  it "keeps Stop as other with its reason" do
    params = build(hook("Stop", { "terminationReason" => "NO_TOOL_CALL" }))[:event_params]

    expect(params).to include(event_type: "other")
    expect(params[:metadata]).to include("antigravity_termination_reason" => "NO_TOOL_CALL")
  end
end
