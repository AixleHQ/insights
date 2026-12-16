# frozen_string_literal: true

require "rails_helper"

RSpec.describe OtelEvents::KiroHookEventBuilder do
  subject(:builder) { described_class.new(resource_attributes: { "service.name" => "kiro-cli" }) }

  let(:organization) { create(:organization) }
  let(:user) { create(:user) }
  let(:project_id) { SecureRandom.uuid }
  let(:base) { { "session_id" => "sess_ab12", "cwd" => "/home/agent/secret-repo" } }
  let(:at) { Time.zone.parse("2026-12-07T13:06:47Z") }

  # Flow's hook script (otlp_hook.py): event.name attribute = the trigger, body = the hook JSON as Kiro wrote it.
  def hook(name, payload = {}, with_event_name: true, body: nil)
    attrs = with_event_name ? [ { "key" => "event.name", "value" => { "stringValue" => name } } ] : []
    { "timeUnixNano" => (at.to_r * 1_000_000_000).to_i.to_s, "attributes" => attrs,
      "body" => body || { "stringValue" => base.merge(payload).to_json } }
  end

  def build(rec, user: self.user)
    builder.call(rec, organization: organization, user: user, project_id: project_id)
  end

  describe "detection" do
    it "is picked for Flow's kiro-cli service name, not KiroEventBuilder" do
      expect(OtelEvents::EventBuilder.detect_builder_class(resource_attributes: { "service.name" => "kiro-cli" }))
        .to eq(described_class)
    end

    it "leaves Kiro's own OTLP (service kiro) to KiroEventBuilder" do
      expect(OtelEvents::EventBuilder.detect_builder_class(resource_attributes: { "service.name" => "kiro" }))
        .to eq(OtelEvents::KiroEventBuilder)
    end
  end

  describe "UserPromptSubmit" do
    it "is a user_prompt whose text goes to the scan, never to metadata" do
      result = build(hook("UserPromptSubmit", { "prompt" => "rotate the key AKIA0000" }))

      expect(result[:event_params]).to include(
        organization_id: organization.id, user_id: user.id, project_id: project_id,
        tool_name: "kiro", ingest_channel: "otlp", event_type: "user_prompt"
      )
      expect(Time.iso8601(result[:event_params][:occurred_at])).to eq(at)
      expect(result[:attrs]).to include("prompt_text" => "rotate the key AKIA0000")
      expect(result[:event_params][:metadata]).to eq(
        "otel_event_name" => "UserPromptSubmit", "kiro_session_id" => "sess_ab12", "event.name" => "UserPromptSubmit"
      )
      expect(result[:event_params][:metadata].to_json).not_to include("AKIA0000", "secret-repo")
    end

    it "adds no prompt_text when the prompt is blank or not a string" do
      [ "  ", nil, { "text" => "hi" } ].each do |prompt|
        result = build(hook("UserPromptSubmit", { "prompt" => prompt }))

        expect(result[:event_params][:event_type]).to eq("user_prompt")
        expect(result[:attrs]).not_to have_key("prompt_text")
      end
    end
  end

  describe "PostToolUse" do
    it "is a tool_use with the tool name and outcome, without input or result" do
      payload = { "tool_name" => "execute_bash", "tool_input" => { "command" => "cat .env" },
                  "tool_response" => { "success" => false, "result" => [ "denied: secret" ] } }
      params = build(hook("PostToolUse", payload))[:event_params]

      expect(params[:event_type]).to eq("tool_use")
      expect(params[:metadata]).to include("tool_name" => "execute_bash", "tool_failed" => true, "kiro_session_id" => "sess_ab12")
      expect(params[:metadata].to_json).not_to include("cat .env", "denied", "secret")
    end

    it "marks a successful call as not failed and leaves the outcome out when Kiro sends a string" do
      ok = build(hook("PostToolUse", { "tool_name" => "fs_read", "tool_response" => { "success" => true } }))
      text = build(hook("PostToolUse", { "tool_name" => "fs_read", "tool_response" => "file contents" }))

      expect(ok[:event_params][:metadata]).to include("tool_failed" => false)
      expect(text[:event_params][:metadata]).not_to have_key("tool_failed")
      expect(text[:event_params][:metadata].to_json).not_to include("file contents")
    end

    it "truncates a long tool name" do
      params = build(hook("PostToolUse", { "tool_name" => "x" * 300 }))[:event_params]

      expect(params[:metadata]["tool_name"].length).to eq(described_class::MAX_TOOL_NAME)
    end
  end

  describe "other triggers" do
    it "keeps the tool name on PreToolUse but no outcome, as other" do
      params = build(hook("PreToolUse", { "tool_name" => "execute_bash", "tool_input" => { "command" => "ls" } }))[:event_params]

      expect(params[:event_type]).to eq("other")
      expect(params[:metadata]).to include("otel_event_name" => "PreToolUse", "tool_name" => "execute_bash")
      expect(params[:metadata]).not_to have_key("tool_failed")
    end

    it "maps SessionStart, Stop, SessionEnd and the older agentSpawn to other, with no usage" do
      { "SessionStart" => "SessionStart", "agentSpawn" => "SessionStart", "Stop" => "Stop",
        "SessionEnd" => "SessionEnd" }.each do |trigger, canonical|
        result = build(hook(trigger, { "assistant_response" => "the reply" }))

        expect(result[:event_params]).to include(event_type: "other")
        expect(result[:event_params].keys).not_to include(:model, :tokens_in, :tokens_out, :cost_usd)
        expect(result[:event_params][:metadata]).to include("otel_event_name" => canonical)
        expect(result[:attrs]).not_to have_key("assistant_text")
      end
    end

    it "reads the trigger case-insensitively, from hook_event_name when Flow sends no event.name" do
      camel = build(hook("userPromptSubmit", { "prompt" => "hi" }))
      fallback = build(hook(nil, { "hook_event_name" => "PostToolUse", "tool_name" => "fs_read" }, with_event_name: false))

      expect(camel[:event_params][:event_type]).to eq("user_prompt")
      expect(fallback[:event_params]).to include(event_type: "tool_use")
      expect(fallback[:event_params][:metadata]).to include("otel_event_name" => "PostToolUse")
    end

    it "treats an unknown trigger as other without an otel_event_name" do
      params = build(hook("Notification"))[:event_params]

      expect(params[:event_type]).to eq("other")
      expect(params[:metadata]).not_to have_key("otel_event_name")
      expect(params[:metadata]).to include("event.name" => "Notification")
    end
  end

  describe "robustness" do
    it "survives a body that is not JSON, not an object, or missing" do
      [ { "stringValue" => "not json" }, { "stringValue" => "[1,2]" }, "{\"prompt\": \"plain string body\"}" ].each do |body|
        expect { build(hook("UserPromptSubmit", body: body)) }.not_to raise_error
      end
      expect(build(hook("UserPromptSubmit", body: { "stringValue" => "not json" }))[:attrs]).not_to have_key("prompt_text")
      expect(build(hook("UserPromptSubmit", body: "{\"prompt\": \"plain\"}"))[:attrs]).to include("prompt_text" => "plain")

      record = hook("UserPromptSubmit").except("body")
      expect(build(record)[:event_params][:metadata]).not_to have_key("kiro_session_id")
    end

    it "keeps the event untracked when there is no user" do
      expect(build(hook("UserPromptSubmit", { "prompt" => "hi" }), user: nil)[:event_params]).not_to have_key(:user_id)
    end
  end
end
