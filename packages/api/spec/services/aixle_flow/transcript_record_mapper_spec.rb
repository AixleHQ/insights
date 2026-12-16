# frozen_string_literal: true

require "rails_helper"

RSpec.describe AixleFlow::TranscriptRecordMapper do
  let(:organization) { create(:organization) }
  let(:connector) { create(:organization_connector, :aixle_flow, organization: organization) }

  let(:transcript_resource) do
    flow_resource("aixle_flow.agent.type" => "antigravity_cli", "aixle_flow.agent.service.name" => "aixle-flow-transcript")
  end

  def map(record, agent_type:)
    resource = flow_resource("aixle_flow.agent.type" => agent_type, "aixle_flow.agent.service.name" => "aixle-flow-transcript")
    described_class.call(
      record: record, resource_attributes: resource,
      parser_resource: AixleFlow::RawRecordMapper.parser_resource(resource),
      attribution: { user_id: nil, project_id: nil, repository_id: nil }, user: nil,
      connector: connector, pricing_organization: nil
    )
  end

  describe "Antigravity (Flow's captured transcript, CLI 1.5.x)" do
    # spec/fixtures/aixle_flow/antigravity_transcript.jsonl is Flow's
    # test/fixtures/files/antigravity/transcript.jsonl: USER_INPUT, PLANNER_RESPONSE, GENERIC, PLANNER_RESPONSE.
    let(:lines) { Rails.root.join("spec/fixtures/aixle_flow/antigravity_transcript.jsonl").read.lines.map(&:strip) }

    def record(line, log_name: "c0ffee-42.transcript.jsonl")
      session_line_record("aixle_flow.transcript", line, log_name: log_name, at: 1.minute.ago)
    end

    it "turns each PLANNER_RESPONSE into a priced usage row" do
      row = map(record(lines[1]), agent_type: "antigravity_cli")

      expect(row).to include(tool_name: "antigravity", event_type: "api_request", model: "gemini-3.8-flash-high",
                             tokens_in: 10_353, cache_read_tokens: 0, tokens_out: 186, cost_source: "server_estimated")
      expect(row[:metadata]).to include("antigravity_conversation_id" => "c0ffee-42", "antigravity_step_index" => 1,
                                        "aixle_flow_log_name" => "c0ffee-42.transcript.jsonl")
    end

    it "keeps input and cache reads apart, as Antigravity reports them" do
      row = map(record(lines[3]), agent_type: "antigravity_cli")

      expect(row).to include(tokens_in: 2_304, cache_read_tokens: 8_312, tokens_out: 16)
    end

    it "skips the other lines by design and keeps no text" do
      [ lines[0], lines[2] ].each do |line|
        expect { map(record(line), agent_type: "antigravity_cli") }
          .to raise_error(described_class::Skipped) { |e| expect(e.reason).to eq("ignored_transcript_line") }
      end

      expect(map(record(lines[1]), agent_type: "antigravity_cli").to_json).not_to include("sleep 6", "shell command")
    end

    it "adds the reply of a planner line with content as a row without usage, the text only in its scan (task 09)" do
      rows = AixleFlow::TranscriptRecordMapper.map(
        record: record(lines[3]), resource_attributes: transcript_resource,
        parser_resource: AixleFlow::RawRecordMapper.parser_resource(transcript_resource),
        attribution: { user_id: nil, project_id: nil, repository_id: nil }, user: nil,
        connector: connector, pricing_organization: nil
      )

      (usage, usage_scan), (reply, reply_scan) = rows
      expect(usage).to include(event_type: "api_request", tokens_out: 16)
      expect(usage_scan).to be_nil
      expect(reply).to include(event_type: "assistant_response", tool_name: "antigravity", tokens_in: nil, tokens_out: nil,
                               cost_usd: nil, unique_value: "#{usage[:unique_value]}:response")
      expect(reply_scan["metadata"]).to include("assistant_text" => "DONE")
      expect(reply.to_json).not_to include("DONE")
    end

    it "adds no reply for a planner line whose content is empty (a tool call)" do
      rows = AixleFlow::TranscriptRecordMapper.map(
        record: record(lines[1]), resource_attributes: transcript_resource,
        parser_resource: AixleFlow::RawRecordMapper.parser_resource(transcript_resource),
        attribution: { user_id: nil, project_id: nil, repository_id: nil }, user: nil,
        connector: connector, pricing_organization: nil
      )

      expect(rows.map { |row, _| row[:event_type] }).to eq([ "api_request" ])
    end

    it "skips a planner line without tokens (older transcripts)" do
      line = { type: "PLANNER_RESPONSE", created_at: "2026-12-06T09:00:00Z", model: "gemini-3.8-flash-high" }

      expect { map(record(line), agent_type: "antigravity_cli") }
        .to raise_error(described_class::Skipped) { |e| expect(e.reason).to eq("no_usage") }
    end

    it "refuses a line that is not JSON" do
      bad = record(lines[1]).merge("body" => { "stringValue" => "{oops" })

      expect { map(bad, agent_type: "antigravity_cli") }.to raise_error(described_class::Invalid)
    end
  end

  describe "Kiro session cost from creditSplit" do
    # The entry Kiro 3.5 rewrites in a session's messages.jsonl after every model call
    # (Flow's test/services/agents/kiro_cli_adapter_test.rb#credit_split_line).
    def credit_line(main:, delegated: 0, auxiliary: 0, at: 1.minute.ago, log_name: "sess_ab12.messages.jsonl", id: SecureRandom.hex(8))
      line = { id: SecureRandom.uuid, timestamp: at.utc.iso8601(3),
               payload: { type: "session_metadata", key: "creditSplit",
                          value: { main: main, delegated: delegated, auxiliary: auxiliary }, executionId: "" } }
      session_line_record("aixle_flow.transcript", line, log_name: log_name, id: id, at: at)
    end

    def kiro(record) = map(record, agent_type: "kiro_cli")

    it "makes one row per Kiro session with the total credits at the included-credit rate" do
      row = kiro(credit_line(main: 1.5, delegated: 0.25, auxiliary: 0.05))

      rate = OtelEvents::KiroEventBuilder::USD_PER_INCLUDED_CREDIT
      expect(row).to include(unique_value: "kiro-session:sess_ab12", tool_name: "kiro", cost_usd: BigDecimal("1.8") * BigDecimal(rate.to_s),
                             tokens_in: nil, cost_source: "client")
      expect(row[:metadata]).to include("kiro_session_id" => "sess_ab12", "kiro_credits_total" => 1.8,
                                        "kiro_credits_main" => 1.5, "kiro_credits_delegated" => 0.25,
                                        "aixle_flow_cost_basis" => "credits")
    end

    it "ignores sub-agent transcripts (their credits are the main file's delegated) and other lines" do
      expect { kiro(credit_line(main: 1, log_name: "sess_ab12.sub-77.jsonl")) }
        .to raise_error(described_class::Skipped) { |e| expect(e.reason).to eq("ignored_transcript_line") }

      prompt = session_line_record("aixle_flow.transcript", { payload: { type: "prompt", content: "deploy it" } },
                                   log_name: "sess_ab12.messages.jsonl", at: 1.minute.ago)
      expect { kiro(prompt) }.to raise_error(described_class::Skipped)
    end
  end

  describe "Kiro replies from the transcript (task 10)" do
    # Line shape from public Kiro session parsers (las-pinter/companion-agents,
    # getagentseal/codeburn): user / assistant lines with a string content, thinking as an
    # assistant line with operationType Reasoning.
    def line(payload, log_name: "sess_ab12.messages.jsonl")
      session_line_record("aixle_flow.transcript", { id: SecureRandom.uuid, timestamp: 1.minute.ago.utc.iso8601(3), payload: payload },
                          log_name: log_name, id: "kiro-line-1", at: 1.minute.ago)
    end

    def kiro_map(record)
      resource = flow_resource("aixle_flow.agent.type" => "kiro_cli", "aixle_flow.agent.service.name" => "aixle-flow-transcript")
      described_class.map(
        record: record, resource_attributes: resource,
        parser_resource: AixleFlow::RawRecordMapper.parser_resource(resource),
        attribution: { user_id: nil, project_id: nil, repository_id: nil }, user: nil,
        connector: connector, pricing_organization: nil
      )
    end

    it "turns an assistant line into a reply row without usage, the text only in its scan" do
      (row, scan), = kiro_map(line({ type: "assistant", operationType: "Say", content: "All set: key rotated.", executionId: "e-1" }))

      expect(row).to include(unique_value: "kiro-line-1", tool_name: "kiro", event_type: "assistant_response",
                             tokens_in: nil, cost_usd: nil)
      expect(row[:metadata]).to include("kiro_session_id" => "sess_ab12")
      expect(scan["metadata"]).to include("assistant_text" => "All set: key rotated.")
      expect(row.to_json).not_to include("key rotated")
    end

    it "skips thinking, the user's line (hooks have it), tool lines, empty replies and sub-agent files" do
      [ { type: "assistant", operationType: "Reasoning", content: "let me think" },
        { type: "user", content: "rotate the key" },
        { type: "tool_call", toolName: "shell", args: {} },
        { type: "assistant", operationType: "Say", content: " " } ].each do |payload|
        expect { kiro_map(line(payload)) }.to raise_error(described_class::Skipped)
      end
      expect { kiro_map(line({ type: "assistant", content: "sub" }, log_name: "sess_ab12.sub-77.jsonl")) }
        .to raise_error(described_class::Skipped)
    end
  end

    it "skips transcripts of runtimes it does not read" do
    rec = session_line_record("aixle_flow.transcript", { type: "x" }, log_name: "c.jsonl", at: 1.minute.ago)

    expect { map(rec, agent_type: "claude_code") }
      .to raise_error(described_class::Skipped) { |e| expect(e.reason).to eq("ignored_transcript_line") }
  end
end
