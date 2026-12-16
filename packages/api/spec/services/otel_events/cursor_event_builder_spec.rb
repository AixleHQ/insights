# frozen_string_literal: true

require "rails_helper"

RSpec.describe OtelEvents::CursorEventBuilder do
  subject(:builder) { described_class.new }

  let(:organization) { create(:organization) }
  let(:user) { create(:user) }
  let(:membership) { create(:organization_membership, user: user, organization: organization) }

  def otlp_record(event_name: "cursor_stop", string_attributes: {}, int_attributes: {}, time_unix_nano: nil)
    string_entries = { "event.name" => event_name, "gen_ai.request.model" => "grok-4.5" }
      .merge(string_attributes)
      .map { |key, value| { "key" => key, "value" => { "stringValue" => value.to_s } } }
    int_entries = { "input_tokens" => 60_602, "output_tokens" => 258 }
      .merge(int_attributes)
      .map { |key, value| { "key" => key, "value" => { "intValue" => value } } }

    { "timeUnixNano" => time_unix_nano, "attributes" => string_entries + int_entries }
  end

  describe "#call" do
    it "returns event_params attributed to the given organization, user and project_id, tool_name always cursor" do
      project_id = SecureRandom.uuid
      result = builder.call(otlp_record, organization: organization, user: user, project_id: project_id)

      expect(result[:event_params]).to include(
        organization_id: organization.id,
        user_id: user.id,
        tool_name: "cursor",
        project_id: project_id,
        ingest_channel: "otlp",
        model: "grok-4.5"
      )
    end

    it "maps input_tokens/output_tokens onto tokens_in/tokens_out" do
      result = builder.call(
        otlp_record(int_attributes: { "input_tokens" => 100, "output_tokens" => 42 }),
        organization: organization, user: user, project_id: nil
      )
      expect(result[:event_params][:tokens_in]).to eq(100)
      expect(result[:event_params][:tokens_out]).to eq(42)
    end

    it "maps cursor.cache_read_tokens/cursor.cache_write_tokens onto top-level cache_read_tokens/cache_write_tokens" do
      result = builder.call(
        otlp_record(int_attributes: { "cursor.cache_read_tokens" => 29_440, "cursor.cache_write_tokens" => 0 }),
        organization: organization, user: user, project_id: nil
      )
      expect(result[:event_params][:cache_read_tokens]).to eq(29_440)
      expect(result[:event_params]).to have_key(:cache_write_tokens)
      expect(result[:event_params][:cache_write_tokens]).to eq(0)
    end

    it "does not set cost_usd — ToolEvents::Upsert computes it server-side from tokens + model" do
      result = builder.call(otlp_record, organization: organization, user: user, project_id: nil)
      expect(result[:event_params]).not_to have_key(:cost_usd)
    end

    it "maps cursor_stop to api_request, not assistant_response — it carries tokens/cost, never text" do
      result = builder.call(otlp_record(event_name: "cursor_stop"), organization: organization, user: user, project_id: nil)
      expect(result[:event_params][:event_type]).to eq("api_request")
    end

    it "falls back unmapped event names to other" do
      result = builder.call(otlp_record(event_name: "something_new"), organization: organization, user: user, project_id: nil)
      expect(result[:event_params][:event_type]).to eq("other")
    end

    it "defaults occurred_at to the current time when timeUnixNano is blank" do
      result = builder.call(otlp_record(time_unix_nano: nil), organization: organization, user: user, project_id: nil)
      expect(Time.iso8601(result[:event_params][:occurred_at])).to be_within(5.seconds).of(Time.current)
    end

    it "strips rejected attribute keys from attrs, defensively, even though the producer never sends them" do
      result = builder.call(
        otlp_record(string_attributes: { "user.email" => "leaked@example.com", "command" => "rm -rf /" }),
        organization: organization, user: user, project_id: nil
      )
      expect(result[:attrs]).not_to have_key("user.email")
      expect(result[:attrs]).not_to have_key("command")
    end

    describe "prompt/response text (AIX-753)" do
      def prompt_record(prompt: "how do I redact this")
        {
          "timeUnixNano" => nil,
          "attributes" => [
            { "key" => "event.name", "value" => { "stringValue" => "cursor_before_submit_prompt" } },
            { "key" => "gen_ai.provider.name", "value" => { "stringValue" => "cursor" } },
            { "key" => "prompt", "value" => { "stringValue" => prompt } },
            { "key" => "cursor.conversation_id", "value" => { "stringValue" => "conv-1" } }
          ]
        }
      end

      def response_record(response: "here is how")
        {
          "timeUnixNano" => nil,
          "attributes" => [
            { "key" => "event.name", "value" => { "stringValue" => "cursor_after_agent_response" } },
            { "key" => "gen_ai.provider.name", "value" => { "stringValue" => "cursor" } },
            { "key" => "response", "value" => { "stringValue" => response } },
            { "key" => "cursor.conversation_id", "value" => { "stringValue" => "conv-1" } }
          ]
        }
      end

      it "maps cursor_before_submit_prompt to user_prompt and renames prompt -> prompt_text" do
        result = builder.call(prompt_record, organization: organization, user: user, project_id: nil)
        expect(result[:event_params][:event_type]).to eq("user_prompt")
        expect(result[:attrs]["prompt_text"]).to eq("how do I redact this")
        expect(result[:event_params][:metadata]).not_to have_key("prompt_text")
        expect(result[:attrs]).not_to have_key("prompt")
      end

      it "maps cursor_after_agent_response to assistant_response and renames response -> assistant_text" do
        result = builder.call(response_record, organization: organization, user: user, project_id: nil)
        expect(result[:event_params][:event_type]).to eq("assistant_response")
        expect(result[:attrs]["assistant_text"]).to eq("here is how")
        expect(result[:event_params][:metadata]).not_to have_key("assistant_text")
        expect(result[:attrs]).not_to have_key("response")
      end

      it "carries no model/tokens on a prompt-only or response-only record — those live on the stop event only" do
        result = builder.call(prompt_record, organization: organization, user: user, project_id: nil)
        expect(result[:event_params]).not_to have_key(:model)
        expect(result[:event_params]).not_to have_key(:tokens_in)
      end
    end
  end
end
