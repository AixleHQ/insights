# frozen_string_literal: true

require "rails_helper"

RSpec.describe OtelEvents::ClaudeCodeEventBuilder do
  subject(:builder) { described_class.new }

  let(:organization) { create(:organization) }
  let(:user) { create(:user) }
  let(:membership) { create(:organization_membership, user: user, organization: organization) }

  def otlp_record(event_name: "api_request", attributes: {}, time_unix_nano: nil)
    {
      "timeUnixNano" => time_unix_nano,
      "attributes" => { "event.name" => event_name }.merge(attributes).map do |key, value|
        { "key" => key, "value" => { "stringValue" => value.to_s } }
      end
    }
  end

  describe "#call" do
    it "maps cache tokens to the canonical columns and keeps input_tokens as the base count" do
      record = otlp_record(attributes: {
        "input_tokens" => 120, "output_tokens" => 30, "cache_read_tokens" => 900, "cache_creation_tokens" => 40
      })
      params = builder.call(record, organization: organization, user: user, project_id: nil)[:event_params]

      expect(params).to include(tokens_in: 120, tokens_out: 30, cache_read_tokens: 900, cache_write_tokens: 40)
    end

    it "persists the canonical prompt_id from the vendor prompt.id attribute" do
      record = otlp_record(attributes: { "prompt.id" => "p-77", "model" => "claude-sonnet-4-5", "input_tokens" => 5 })
      params = builder.call(record, organization: organization, user: user, project_id: nil)[:event_params]
      event = ToolEvents::Upsert.call(params)[:tool_event]

      expect(event).to have_attributes(prompt_id: "p-77", ingest_channel: "otlp", schema_version: "v2")
      expect(event).to satisfy_event_contract
    end

    it "returns event_params attributed to the given tool_account and project_id" do
      project_id = SecureRandom.uuid
      result = builder.call(otlp_record, organization: organization, user: user, project_id: project_id)

      expect(result[:event_params]).to include(
        organization_id: organization.id,
        user_id: user.id,
        tool_name: "claude_code",
        project_id: project_id,
        ingest_channel: "otlp"
      )
    end

    it "threads repository_id into event_params when provided (AIX-859)" do
      repository_id = SecureRandom.uuid
      result = builder.call(otlp_record, organization: organization, user: user, project_id: nil, repository_id: repository_id)

      expect(result[:event_params]).to include(repository_id: repository_id)
    end

    it "always sets tool_name to claude_code — the credential names an org, never a tool" do
      result = builder.call(otlp_record, organization: organization, user: user, project_id: nil)

      expect(result[:event_params][:tool_name]).to eq("claude_code")
    end

    it "omits user_id entirely when the caller could not be identified (AIX-788)" do
      result = builder.call(otlp_record, organization: organization, user: nil, project_id: nil)

      expect(result[:event_params]).not_to have_key(:user_id)
      expect(result[:event_params][:organization_id]).to eq(organization.id)
    end

    it "maps a known event.name to its ToolEvent event_type" do
      result = builder.call(otlp_record(event_name: "tool_result"), organization: organization, user: user, project_id: nil)
      expect(result[:event_params][:event_type]).to eq("tool_use")
    end

    it "falls back unmapped event names to other" do
      result = builder.call(otlp_record(event_name: "something_new"), organization: organization, user: user, project_id: nil)
      expect(result[:event_params][:event_type]).to eq("other")
    end

    it "defaults occurred_at to the current time when timeUnixNano is blank" do
      result = builder.call(otlp_record(time_unix_nano: nil), organization: organization, user: user, project_id: nil)
      expect(Time.iso8601(result[:event_params][:occurred_at])).to be_within(5.seconds).of(Time.current)
    end

    it "strips rejected attribute keys from attrs" do
      result = builder.call(
        otlp_record(attributes: { "user.email" => "leaked@example.com", "bash_command" => "rm -rf /" }),
        organization: organization, user: user, project_id: nil
      )
      expect(result[:attrs]).not_to have_key("user.email")
      expect(result[:attrs]).not_to have_key("bash_command")
    end

    it "strips rejected attribute keys from the raw_record handed to raw storage" do
      result = builder.call(
        otlp_record(attributes: {
          "user.email" => "leaked@example.com",
          "bash_command" => "rm -rf /",
          "tool_input.command" => "echo leaked",
          "model" => "claude-sonnet-5"
        }),
        organization: organization, user: user, project_id: nil
      )

      raw_keys = result[:raw_record]["attributes"].map { |attribute| attribute["key"] }
      expect(raw_keys).not_to include("user.email", "bash_command", "tool_input.command")
      expect(raw_keys).to include("event.name", "model")
    end

    it "strips namespaced tool_parameters./tool_input. attributes regardless of the specific field name" do
      result = builder.call(
        otlp_record(attributes: {
          "tool_input.command" => "echo hello-otel-strip-bash && pwd",
          "tool_input.file_path" => "/tmp/aixle-otel-strip.txt",
          "tool_parameters.bash_command" => "echo",
          "tool_parameters.full_command" => "echo hello-otel-strip-bash && pwd",
          "tool_parameters.skill_name" => "some-skill"
        }),
        organization: organization, user: user, project_id: nil
      )

      expect(result[:attrs].keys).not_to include(
        "tool_input.command", "tool_input.file_path",
        "tool_parameters.bash_command", "tool_parameters.full_command", "tool_parameters.skill_name"
      )
    end

    it "strips the bare tool_input/tool_parameters attributes when sent as a single JSON blob" do
      result = builder.call(
        otlp_record(attributes: {
          "tool_input" => '{"command":"echo hello-otel-strip-bash && pwd","description":"Run echo and pwd"}',
          "tool_parameters" => '{"bash_command":"echo","full_command":"echo hello-otel-strip-bash && pwd"}'
        }),
        organization: organization, user: user, project_id: nil
      )

      expect(result[:attrs].keys).not_to include("tool_input", "tool_parameters")
    end

    it "strips raw API body attributes regardless of which body key is used" do
      result = builder.call(
        otlp_record(attributes: {
          "body" => '{"content":"leaked assistant text"}',
          "request_body" => '{"messages":[]}',
          "response_body" => '{"content":"leaked"}'
        }),
        organization: organization, user: user, project_id: nil
      )

      expect(result[:attrs].keys).not_to include("body", "request_body", "response_body")
    end

    it "keeps size-only and non-content tool attributes" do
      result = builder.call(
        otlp_record(attributes: {
          "tool_name" => "Bash",
          "tool_input_size_bytes" => "42",
          "tool_result_size_bytes" => "128"
        }),
        organization: organization, user: user, project_id: nil
      )

      expect(result[:attrs]).to include(
        "tool_name" => "Bash",
        "tool_input_size_bytes" => "42",
        "tool_result_size_bytes" => "128"
      )
    end

    it "renames prompt/response attrs to prompt_text/assistant_text" do
      result = builder.call(
        otlp_record(attributes: { "prompt" => "hi", "response" => "hello" }),
        organization: organization, user: user, project_id: nil
      )
      expect(result[:attrs]["prompt_text"]).to eq("hi")
      expect(result[:attrs]["assistant_text"]).to eq("hello")
      expect(result[:attrs]).not_to have_key("prompt")
      expect(result[:attrs]).not_to have_key("response")
    end

    it "keeps prompt/assistant text out of event_params metadata" do
      result = builder.call(
        otlp_record(attributes: { "prompt" => "hi", "response" => "hello", "model" => "claude-sonnet-5" }),
        organization: organization, user: user, project_id: nil
      )
      expect(result[:event_params][:metadata]).not_to include("prompt_text", "assistant_text")
      expect(result[:event_params][:metadata]).to include("model" => "claude-sonnet-5")
    end
  end
end
