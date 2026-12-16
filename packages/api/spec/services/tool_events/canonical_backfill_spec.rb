# frozen_string_literal: true

require "rails_helper"

RSpec.describe ToolEvents::CanonicalBackfill do
  let(:organization) { create(:organization) }
  let(:user) { create(:user) }

  LEGACY_COLUMNS = {
    schema_version: "v1", ingest_channel: "other", cost_source: "server_estimated",
    principal_resolution: "native", aggregation_level: "raw"
  }.freeze

  def legacy_event(tool_name: "claude_code", user: self.user, metadata: {}, **extra)
    ToolEvent.create!(organization: organization, user: user, tool_name: tool_name, event_type: "chat",
                      occurred_at: Time.current, metadata: metadata, **LEGACY_COLUMNS, **extra)
  end

  describe ".call" do
    describe "ingest_channel" do
      it "uses a valid channel recorded in metadata" do
        event = legacy_event(metadata: { "ingest_channel" => "otlp" })
        described_class.call

        expect(event.reload.ingest_channel).to eq("otlp")
      end

      it "ignores an unknown metadata channel and falls back to inference" do
        event = legacy_event(tool_name: "github", metadata: { "ingest_channel" => "carrier_pigeon" })
        described_class.call

        expect(event.reload.ingest_channel).to eq("webhook")
      end

      %w[github gitlab bitbucket jira linear].each do |tool|
        it "infers webhook for #{tool}" do
          event = legacy_event(tool_name: tool)
          described_class.call

          expect(event.reload.ingest_channel).to eq("webhook")
        end
      end

      it "infers cloudwatch for bedrock rows carrying a request_id" do
        event = legacy_event(tool_name: "bedrock_api", metadata: { "request_id" => "r-1" })
        described_class.call

        expect(event.reload.ingest_channel).to eq("cloudwatch")
      end

      it "infers provider_sync only for reconciled provider usage rows" do
        synced = legacy_event(tool_name: "anthropic_api", metadata: { "reconciled" => true })
        gateway = legacy_event(tool_name: "anthropic_api", metadata: { "provider" => "anthropic" })
        described_class.call

        expect(synced.reload.ingest_channel).to eq("provider_sync")
        expect(gateway.reload.ingest_channel).to eq("other")
      end

      it "infers package for claude_code and cursor rows written by the package readers" do
        rows = [
          legacy_event(metadata: { "transcript_source" => "claude_jsonl" }),
          legacy_event(metadata: { "cost_model" => "derivative" }),
          legacy_event(tool_name: "cursor", metadata: { "transcript_source" => "agent_transcript" }),
          legacy_event(tool_name: "cursor", metadata: { "cost_model" => "estimated_line_count" }),
          legacy_event(tool_name: "cursor", metadata: { "cost_model" => "cursor_hook" })
        ]
        described_class.call

        expect(rows.map { |e| e.reload.ingest_channel }).to all(eq("package"))
      end

      it "does not infer package for other tools or for rows without package markers" do
        other_tool = legacy_event(tool_name: "windsurf", metadata: { "transcript_source" => "claude_jsonl" })
        unmarked = legacy_event(tool_name: "cursor", metadata: { "risk_level" => "low" })
        described_class.call

        expect([ other_tool, unmarked ].map { |e| e.reload.ingest_channel }).to all(eq("other"))
      end

      it "prefers a valid channel recorded in metadata over the package markers" do
        event = legacy_event(metadata: { "ingest_channel" => "otlp", "transcript_source" => "claude_jsonl" })
        described_class.call

        expect(event.reload.ingest_channel).to eq("otlp")
      end

      it "leaves an undeterminable channel as other" do
        event = legacy_event
        described_class.call

        expect(event.reload.ingest_channel).to eq("other")
      end
    end

    describe "prompt_id" do
      it "reads prompt_id, aixle.prompt.id and prompt.id in that order" do
        a = legacy_event(metadata: { "prompt_id" => "p-a", "prompt.id" => "ignored" })
        b = legacy_event(metadata: { "aixle.prompt.id" => "p-b" })
        c = legacy_event(metadata: { "prompt.id" => "p-c" })
        described_class.call

        expect([ a, b, c ].map { |e| e.reload.prompt_id }).to eq(%w[p-a p-b p-c])
      end

      it "treats blank values as null and falls through to the next key" do
        blank = legacy_event(metadata: { "prompt_id" => "  ", "prompt.id" => "" })
        fallthrough = legacy_event(metadata: { "prompt_id" => "", "prompt.id" => "p-d" })
        described_class.call

        expect(blank.reload.prompt_id).to be_nil
        expect(fallthrough.reload.prompt_id).to eq("p-d")
      end
    end

    describe "cost_source" do
      it "is client only where metadata says client" do
        client = legacy_event(metadata: { "cost_source" => "client" })
        estimated = legacy_event(metadata: { "cost_source" => "server_estimated" })
        old_backfill = legacy_event(metadata: { "cost_source" => "backfill" })
        missing = legacy_event
        described_class.call

        expect([ client, estimated, old_backfill, missing ].map { |e| e.reload.cost_source })
          .to eq(%w[client server_estimated server_estimated server_estimated])
      end
    end

    describe "principal_resolution" do
      it "is unresolved without a user and native otherwise" do
        anonymous = legacy_event(user: nil)
        known = legacy_event
        described_class.call

        expect(anonymous.reload.principal_resolution).to eq("unresolved")
        expect(known.reload.principal_resolution).to eq("native")
      end
    end

    it "keeps legacy rows at schema_version v1 and aggregation_level raw" do
      event = legacy_event(metadata: { "ingest_channel" => "otlp", "session_id" => "s-1" })
      described_class.call

      expect(event.reload).to have_attributes(schema_version: "v1", aggregation_level: "raw")
    end

    it "never touches v2 rows" do
      event = legacy_event(metadata: { "ingest_channel" => "otlp", "prompt_id" => "p-1", "cost_source" => "client" },
                           user: nil)
      event.update_columns(schema_version: "v2")
      described_class.call

      expect(event.reload).to have_attributes(
        ingest_channel: "other", prompt_id: nil, cost_source: "server_estimated", principal_resolution: "native"
      )
    end

    it "never overwrites a column that already holds a non-default value (metadata may have changed since)" do
      event = legacy_event(user: user, metadata: {}, ingest_channel: "package", cost_source: "client")
      event.update_columns(prompt_id: "kept")
      before = event.reload.attributes.slice("ingest_channel", "cost_source", "prompt_id", "principal_resolution")

      expect(described_class.pending?).to be(false)
      expect(described_class.call.updated).to eq(0)
      expect(event.reload.attributes.slice(*before.keys)).to eq(before)
    end

    it "is idempotent" do
      legacy_event(tool_name: "github", metadata: { "prompt_id" => "p-1" })

      expect(described_class.call.updated).to eq(1)
      expect(described_class.call.updated).to eq(0)
    end

    it "leaves rows that already match the target alone" do
      legacy_event

      expect(described_class.call.updated).to eq(0)
    end

    it "does not change tokens, cost, metadata or occurred_at" do
      event = legacy_event(tool_name: "github", tokens_in: 10, tokens_out: 5, cost_usd: 0.5,
                           metadata: { "prompt_id" => "p-1", "cost_source" => "client" })
      before = event.reload.attributes.slice("tokens_in", "tokens_out", "cost_usd", "metadata", "occurred_at")
      described_class.call

      expect(event.reload.attributes.slice(*before.keys)).to eq(before)
    end

    it "keeps the totals of the usage continuous aggregates source unchanged" do
      legacy_event(tool_name: "github", tokens_in: 10, cost_usd: 1)
      legacy_event(tokens_in: 20, cost_usd: 2)

      expect { described_class.call }.not_to(change { ToolEvent.sum(:tokens_in) + ToolEvent.sum(:cost_usd) })
    end
  end

  describe "dry run" do
    it "reports per-column counts and writes nothing" do
      legacy_event(tool_name: "github", metadata: { "prompt_id" => "p-1", "cost_source" => "client" })
      legacy_event(user: nil)

      result = described_class.call(dry_run: true)

      expect(result.updated).to eq(0)
      expect(result.dry_run_counts).to include(
        ingest_channel: { "webhook" => 1 },
        prompt_id: { "true" => 1 },
        cost_source: { "client" => 1 },
        principal_resolution: { "unresolved" => 1 }
      )
      expect(ToolEvent.pluck(:ingest_channel, :prompt_id).uniq).to eq([ [ "other", nil ] ])
    end
  end

  describe ".revert" do
    it "resets v1 rows to the legacy defaults and leaves v2 rows alone" do
      legacy = legacy_event(tool_name: "github", user: nil, metadata: { "prompt_id" => "p-1", "cost_source" => "client" })
      current = legacy_event(tool_name: "github")
      current.update_columns(schema_version: "v2", ingest_channel: "webhook")
      described_class.call
      expect(legacy.reload.ingest_channel).to eq("webhook")

      described_class.revert

      expect(legacy.reload).to have_attributes(
        ingest_channel: "other", prompt_id: nil, cost_source: "server_estimated", principal_resolution: "native"
      )
      expect(current.reload.ingest_channel).to eq("webhook")
    end
  end
end
