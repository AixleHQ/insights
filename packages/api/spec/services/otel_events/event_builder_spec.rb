# frozen_string_literal: true

require "rails_helper"

RSpec.describe OtelEvents::EventBuilder do
  def record_with_attrs(attrs)
    { "attributes" => attrs.map { |k, v| { "key" => k, "value" => { "stringValue" => v } } } }
  end

  describe ".for" do
    context "ordered payload detector (AIX-773)" do
      it "matches on resource service.name first" do
        builder = described_class.for(record: record_with_attrs("event.name" => "api_request"),
                                              resource_attributes: { "service.name" => "cursor" })
        expect(builder).to be_a(OtelEvents::CursorEventBuilder)
      end

      it "recognises Claude Code by its resource service.name" do
        builder = described_class.for(record: record_with_attrs({}),
                                              resource_attributes: { "service.name" => "claude-code" })
        expect(builder).to be_a(OtelEvents::ClaudeCodeEventBuilder)
      end

      it "falls to event.name when service.name is unknown" do
        builder = described_class.for(record: record_with_attrs("event.name" => "cursor_stop"),
                                              resource_attributes: { "service.name" => "unknown_service" })
        expect(builder).to be_a(OtelEvents::CursorEventBuilder)
      end

      it "recognises Claude Code by a known bare event.name" do
        record = record_with_attrs("event.name" => "user_prompt")
        expect(described_class.for(record: record)).to be_a(OtelEvents::ClaudeCodeEventBuilder)
      end

      it "recognises Claude Code by the fully qualified claude_code.* event.name form" do
        record = record_with_attrs("event.name" => "claude_code.api_request")
        expect(described_class.for(record: record)).to be_a(OtelEvents::ClaudeCodeEventBuilder)
      end

      it "falls to gen_ai.provider.name last (the original AIX-753 signal)" do
        record = record_with_attrs("gen_ai.provider.name" => "cursor")
        expect(described_class.for(record: record)).to be_a(OtelEvents::CursorEventBuilder)
      end

      it "reads gen_ai.client.name as well" do
        record = record_with_attrs("gen_ai.client.name" => "cursor")
        expect(described_class.for(record: record)).to be_a(OtelEvents::CursorEventBuilder)
      end

      it "is exact-match on the provider value, not fooled by a lookalike" do
        record = record_with_attrs("gen_ai.provider.name" => "Cursor")
        expect(described_class.for(record: record)).to be_a(OtelEvents::GenericEventBuilder)
      end

      it "recognises Codex by its resource service.name (AIX-774)" do
        builder = described_class.for(record: record_with_attrs({}),
                                              resource_attributes: { "service.name" => "codex_exec" })
        expect(builder).to be_a(OtelEvents::CodexEventBuilder)
      end

      it "recognises Codex by the codex.* event.name prefix when service.name is absent" do
        record = record_with_attrs("event.name" => "codex.sse_event")
        expect(described_class.for(record: record)).to be_a(OtelEvents::CodexEventBuilder)
      end

      it "recognises an unmapped codex.* event.name by prefix alone" do
        record = record_with_attrs("event.name" => "codex.some_future_event")
        expect(described_class.for(record: record)).to be_a(OtelEvents::CodexEventBuilder)
      end

      it "does not claim Codex from gen_ai.provider.name = OpenAI" do
        record = record_with_attrs("gen_ai.provider.name" => "OpenAI")
        expect(described_class.for(record: record)).to be_a(OtelEvents::GenericEventBuilder)
      end

      it "recognises Gemini CLI by its resource service.name (AIX-775)" do
        builder = described_class.for(record: record_with_attrs({}),
                                              resource_attributes: { "service.name" => "gemini-cli" })
        expect(builder).to be_a(OtelEvents::GeminiCliEventBuilder)
      end

      it "recognises Gemini CLI by the gemini_cli. event.name prefix when service.name is absent" do
        record = record_with_attrs("event.name" => "gemini_cli.user_prompt")
        expect(described_class.for(record: record)).to be_a(OtelEvents::GeminiCliEventBuilder)
      end

      it "recognises an unmapped gemini_cli.* event.name by prefix alone" do
        record = record_with_attrs("event.name" => "gemini_cli.some_future_event")
        expect(described_class.for(record: record)).to be_a(OtelEvents::GeminiCliEventBuilder)
      end

      it "recognises Kiro by its resource service.name and kiro_ event.name prefix" do
        builder = described_class.for(record: record_with_attrs({}), resource_attributes: { "service.name" => "kiro" })
        expect(builder).to be_a(OtelEvents::KiroEventBuilder)
        record = record_with_attrs("event.name" => "kiro_user_prompt")
        expect(described_class.for(record: record)).to be_a(OtelEvents::KiroEventBuilder)
      end

      it "does not claim the Kiro enterprise export (service.name kiro-enterprise)" do
        builder = described_class.for(record: record_with_attrs({}),
                                      resource_attributes: { "service.name" => "kiro-enterprise" })
        expect(builder).to be_a(OtelEvents::GenericEventBuilder)
      end

      it "recognises the un-prefixed end_session event by exact event.name match" do
        record = record_with_attrs("event.name" => "end_session")
        expect(described_class.for(record: record)).to be_a(OtelEvents::GeminiCliEventBuilder)
      end

      it "recognises the gen_ai.client.inference.operation.details duplicate by exact event.name match" do
        record = record_with_attrs("event.name" => "gen_ai.client.inference.operation.details")
        expect(described_class.for(record: record)).to be_a(OtelEvents::GeminiCliEventBuilder)
      end

      it "does not claim Gemini CLI from gen_ai.provider.name" do
        record = record_with_attrs("gen_ai.provider.name" => "gcp.gen_ai")
        expect(described_class.for(record: record)).to be_a(OtelEvents::GenericEventBuilder)
      end

      it "falls through to GenericEventBuilder when nothing matches — not to claude_code" do
        record = record_with_attrs("event.name" => "windsurf.turn_completed")
        builder = described_class.for(record: record,
                                              resource_attributes: { "service.name" => "windsurf" })
        expect(builder).to be_a(OtelEvents::GenericEventBuilder)
      end

      it "falls through to GenericEventBuilder with no record at all" do
        expect(described_class.for(record: nil)).to be_a(OtelEvents::GenericEventBuilder)
      end

      it "falls through to GenericEventBuilder for an empty attribute set" do
        expect(described_class.for(record: { "attributes" => [] }))
          .to be_a(OtelEvents::GenericEventBuilder)
      end
    end
  end

  describe "#call" do
    it "raises NotImplementedError on the abstract base" do
      expect { described_class.new.call({}, organization: nil, user: nil, project_id: nil) }
        .to raise_error(NotImplementedError)
    end
  end

  describe "#call privacy contract, for every builder" do
    let(:organization) { create(:organization) }
    let(:user) { create(:user) }

    [
      OtelEvents::ClaudeCodeEventBuilder,
      OtelEvents::CursorEventBuilder,
      OtelEvents::CodexEventBuilder,
      OtelEvents::GeminiCliEventBuilder,
      OtelEvents::GenericEventBuilder
    ].each do |builder_class|
      context builder_class.name do
        let(:rejected_keys) do
          builder_class::REJECTED_ATTRIBUTE_KEYS +
            builder_class::REJECTED_ATTRIBUTE_KEY_PREFIXES.map { |prefix| "#{prefix}leaked" }
        end
        let(:record) do
          record_with_attrs(
            rejected_keys.index_with { "leaked" }.merge("model" => "some-model", "prompt" => "secret prompt")
          ).merge("timeUnixNano" => "0")
        end
        let(:result) { builder_class.new.call(record, organization: organization, user: user, project_id: nil) }

        it "returns a raw_record with every rejected attribute removed" do
          raw_keys = result[:raw_record]["attributes"].map { |attribute| attribute["key"] }
          expect(raw_keys).not_to include(*rejected_keys)
          expect(raw_keys).to include("model")
        end

        it "lifts only the attribution resource attributes into metadata (AIX-789)" do
          resource_attributes = {
            "user_email" => "dev@example.com", "email" => "alt@example.com",
            "project_name" => "Aixle Flow", "host.name" => "flow-runner-1", "service.name" => "aixle-flow"
          }
          lifted = builder_class.new(resource_attributes: resource_attributes)
                                .call(record, organization: organization, user: user, project_id: nil)

          expect(lifted[:event_params][:metadata]).to include(
            "user_email" => "dev@example.com", "email" => "alt@example.com", "project_name" => "Aixle Flow"
          )
          expect(lifted[:event_params][:metadata]).not_to have_key("host.name")
        end

        it "does not write blank attribution resource attributes" do
          lifted = builder_class.new(resource_attributes: { "user_email" => "", "project_name" => nil })
                                .call(record, organization: organization, user: user, project_id: nil)

          expect(lifted[:event_params][:metadata]).not_to have_key("user_email")
          expect(lifted[:event_params][:metadata]).not_to have_key("project_name")
        end

        it "keeps prompt text out of event_params metadata but in attrs" do
          expect(result[:event_params][:metadata]).not_to have_key("prompt_text")
          expect(result[:attrs]).to include("prompt_text" => "secret prompt")
        end
      end
    end
  end
end
