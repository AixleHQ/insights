# frozen_string_literal: true

require "rails_helper"

RSpec.describe OtelEvents::GenericEventBuilder do
  subject(:builder) { described_class.new(resource_attributes: resource_attributes) }

  let(:resource_attributes) { { "service.name" => "opentelemetry-hooks" } }
  let(:organization) { create(:organization) }
  let(:user) { create(:user) }
  let(:membership) { create(:organization_membership, user: user, organization: organization) }

  def otlp_record(string_attributes: {}, int_attributes: {}, time_unix_nano: nil)
    {
      "timeUnixNano" => time_unix_nano,
      "attributes" =>
        string_attributes.map { |key, value| { "key" => key, "value" => { "stringValue" => value.to_s } } } +
        int_attributes.map { |key, value| { "key" => key, "value" => { "intValue" => value } } }
    }
  end

  describe "#call" do
    context "gen_ai.* token dialect (EVENT-CONTRACT.md 6.3)" do
      it "subtracts cache reads and cache writes from gen_ai.usage.input_tokens to get base tokens_in (FLOW-358)" do
        record = otlp_record(int_attributes: {
          "gen_ai.usage.input_tokens" => 1_000, "gen_ai.usage.output_tokens" => 50,
          "gen_ai.usage.cache_read.input_tokens" => 700, "gen_ai.usage.cache_write.input_tokens" => 100
        })
        params = builder.call(record, organization: organization, user: user, project_id: nil)[:event_params]

        expect(params).to include(tokens_in: 200, tokens_out: 50, cache_read_tokens: 700, cache_write_tokens: 100)
      end

      it "accepts the older semconv names (prompt/completion tokens, cache_creation)" do
        record = otlp_record(int_attributes: {
          "gen_ai.usage.prompt_tokens" => 40, "gen_ai.usage.completion_tokens" => 9,
          "gen_ai.usage.cache_creation.input_tokens" => 3
        })
        params = builder.call(record, organization: organization, user: user, project_id: nil)[:event_params]

        expect(params).to include(tokens_in: 40, tokens_out: 9, cache_write_tokens: 3)
      end

      it "never produces a negative tokens_in" do
        record = otlp_record(int_attributes: {
          "gen_ai.usage.input_tokens" => 10, "gen_ai.usage.cache_read.input_tokens" => 50
        })

        expect(builder.call(record, organization: organization, user: user, project_id: nil)[:event_params][:tokens_in]).to eq(0)
      end

      it "takes a bare input_tokens as sent (no defined semantics, nothing to subtract)" do
        record = otlp_record(int_attributes: { "input_tokens" => 200, "gen_ai.usage.cache_read.input_tokens" => 50 })

        expect(builder.call(record, organization: organization, user: user, project_id: nil)[:event_params][:tokens_in]).to eq(200)
      end

      it "persists the canonical aixle.prompt.id as prompt_id" do
        record = otlp_record(string_attributes: { "aixle.prompt.id" => "gen-1", "gen_ai.request.model" => "gpt-4o" })
        params = builder.call(record, organization: organization, user: user, project_id: nil)[:event_params]

        expect(ToolEvents::Upsert.call(params)[:tool_event].prompt_id).to eq("gen-1")
      end
    end

    it "attributes the event to the token's organization/user/project and stamps the otlp channel" do
      project_id = SecureRandom.uuid
      result = builder.call(otlp_record, organization: organization, user: user, project_id: project_id)

      expect(result[:event_params]).to include(
        organization_id: organization.id,
        user_id: user.id,
        project_id: project_id,
        ingest_channel: "otlp",
        event_type: "other"
      )
    end

    context "tool_name" do
      it "is always custom — nothing in the request identifies a tool" do
        result = builder.call(otlp_record, organization: organization, user: user, project_id: nil)

        expect(result[:event_params][:tool_name]).to eq("custom")
        expect(ToolEvent::TOOL_NAMES).to include(result[:event_params][:tool_name])
      end
    end

    context "GenAI semantic conventions (best effort)" do
      it "reads gen_ai.request.model and gen_ai.usage.* tokens" do
        record = otlp_record(
          string_attributes: { "gen_ai.request.model" => "gpt-5-codex" },
          int_attributes: { "gen_ai.usage.input_tokens" => 1_200, "gen_ai.usage.output_tokens" => 340 }
        )
        result = builder.call(record, organization: organization, user: user, project_id: nil)

        expect(result[:event_params]).to include(model: "gpt-5-codex", tokens_in: 1_200, tokens_out: 340)
      end

      it "prefers the response model, the one that answered (FLOW-358)" do
        record = otlp_record(string_attributes: { "gen_ai.request.model" => "gpt-5", "gen_ai.response.model" => "gpt-5-2026-11-01" })
        result = builder.call(record, organization: organization, user: user, project_id: nil)

        expect(result[:event_params][:model]).to eq("gpt-5-2026-11-01")
      end

      it "falls back to gen_ai.response.model when no request model is present" do
        record = otlp_record(string_attributes: { "gen_ai.response.model" => "gemini-3-pro" })
        result = builder.call(record, organization: organization, user: user, project_id: nil)

        expect(result[:event_params][:model]).to eq("gemini-3-pro")
      end

      it "falls back to the bare input_tokens/output_tokens spelling" do
        record = otlp_record(int_attributes: { "input_tokens" => 10, "output_tokens" => 5 })
        result = builder.call(record, organization: organization, user: user, project_id: nil)

        expect(result[:event_params]).to include(tokens_in: 10, tokens_out: 5)
      end

      it "never invents a cost — an unknown producer's cost field name is unknown" do
        record = otlp_record(string_attributes: { "cost" => "1.23", "total_cost_usd" => "4.56" })
        result = builder.call(record, organization: organization, user: user, project_id: nil)

        expect(result[:event_params]).not_to have_key(:cost_usd)
      end

      it "omits model and tokens entirely for an empty attribute set" do
        result = builder.call(otlp_record, organization: organization, user: user, project_id: nil)

        expect(result[:event_params]).not_to have_key(:model)
        expect(result[:event_params]).not_to have_key(:tokens_in)
        expect(result[:event_params]).not_to have_key(:tokens_out)
      end
    end

    context "occurred_at" do
      it "derives occurred_at from timeUnixNano" do
        moment = Time.utc(2026, 9, 14, 12, 0, 0)
        record = otlp_record(time_unix_nano: (moment.to_f * 1_000_000_000).to_i.to_s)
        result = builder.call(record, organization: organization, user: user, project_id: nil)

        expect(Time.parse(result[:event_params][:occurred_at])).to be_within(1.second).of(moment)
      end

      it "falls back to now when timeUnixNano is missing or zero" do
        result = builder.call(otlp_record(time_unix_nano: "0"), organization: organization, user: user, project_id: nil)

        expect(Time.parse(result[:event_params][:occurred_at])).to be_within(5.seconds).of(Time.current)
      end
    end

    context "metadata breadcrumbs" do
      it "flags the event as unrecognised and records the producer's service.name and event.name" do
        record = otlp_record(string_attributes: { "event.name" => "codex.turn_completed" })
        result = builder.call(record, organization: organization, user: user, project_id: nil)

        expect(result[:event_params][:metadata]).to include(
          "otel_unrecognised" => true,
          "otel_service_name" => "opentelemetry-hooks",
          "otel_event_name" => "codex.turn_completed"
        )
      end

      it "omits otel_service_name when the resource carried none" do
        result = described_class.new.call(otlp_record, organization: organization, user: user, project_id: nil)

        expect(result[:event_params][:metadata]).not_to have_key("otel_service_name")
        expect(result[:event_params][:metadata]["otel_unrecognised"]).to be(true)
      end

      it "keeps unknown-but-harmless attributes so a later builder can be written from them" do
        record = otlp_record(string_attributes: { "codex.turn.id" => "abc123" })
        result = builder.call(record, organization: organization, user: user, project_id: nil)

        expect(result[:event_params][:metadata]["codex.turn.id"]).to eq("abc123")
      end
    end

    context "privacy strip" do
      %w[user.email bash_command full_command file_path git_commit_id body_ref
         tool_input tool_output command content agent_message error_message text].each do |key|
        it "drops #{key}, the union of every tool-specific denylist" do
          record = otlp_record(string_attributes: { key => "secret-value" })
          result = builder.call(record, organization: organization, user: user, project_id: nil)

          expect(result[:attrs]).not_to have_key(key)
          expect(result[:event_params][:metadata]).not_to have_key(key)
        end
      end

      %w[codex.user_email run.cwd shell.cmd tool.file_path exporter.api_key vault.secret
         db.password auth.credential].each do |key|
        it "drops #{key} via the suffix guard — an unknown tool's vocabulary is not enumerable" do
          record = otlp_record(string_attributes: { key => "secret-value" })
          result = builder.call(record, organization: organization, user: user, project_id: nil)

          expect(result[:attrs]).not_to have_key(key)
        end
      end

      %w[function_args mcp_server_name].each do |key|
        it "drops #{key}, Gemini CLI's own denylist additions (AIX-775)" do
          record = otlp_record(string_attributes: { key => "secret-value" })
          result = builder.call(record, organization: organization, user: user, project_id: nil)

          expect(result[:attrs]).not_to have_key(key)
          expect(result[:event_params][:metadata]).not_to have_key(key)
        end
      end

      it "does not let the suffix guard swallow the semantic-convention fields" do
        record = otlp_record(
          string_attributes: { "gen_ai.request.model" => "gpt-5-codex", "event.name" => "x" },
          int_attributes: { "gen_ai.usage.input_tokens" => 7 }
        )
        result = builder.call(record, organization: organization, user: user, project_id: nil)

        expect(result[:attrs].keys)
          .to include("gen_ai.request.model", "gen_ai.usage.input_tokens", "event.name")
      end

      it "renames prompt/response to prompt_text/assistant_text like every other builder" do
        record = otlp_record(string_attributes: { "prompt" => "hi", "response" => "hello" })
        result = builder.call(record, organization: organization, user: user, project_id: nil)

        expect(result[:attrs]).to include("prompt_text" => "hi", "assistant_text" => "hello")
        expect(result[:attrs]).not_to have_key("prompt")
        expect(result[:attrs]).not_to have_key("response")
      end

      it "keeps stripping a record-level email even though the resource-level one is lifted (AIX-789)" do
        record = otlp_record(string_attributes: { "email" => "record@example.com", "user_email" => "record@example.com" })
        lifted = described_class.new(resource_attributes: { "user_email" => "resource@example.com" })
                                .call(record, organization: organization, user: user, project_id: nil)

        expect(lifted[:attrs]).not_to have_key("email")
        expect(lifted[:attrs]).not_to have_key("user_email")
        expect(lifted[:event_params][:metadata]).not_to have_key("email")
        expect(lifted[:event_params][:metadata]["user_email"]).to eq("resource@example.com")
        expect(lifted[:raw_record]["attributes"].map { |attribute| attribute["key"] })
          .not_to include("email", "user_email")
      end

      it "never lets a client-supplied ingest_channel or project_id through" do
        record = otlp_record(string_attributes: { "ingest_channel" => "package", "project_id" => "spoofed" })
        result = builder.call(record, organization: organization, user: user, project_id: nil)

        expect(result[:attrs]).not_to have_key("ingest_channel")
        expect(result[:attrs]).not_to have_key("project_id")
      end
    end
  end
end
