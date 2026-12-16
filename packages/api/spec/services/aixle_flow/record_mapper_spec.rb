# frozen_string_literal: true

require "rails_helper"

RSpec.describe AixleFlow::RecordMapper do
  let(:organization) { create(:organization) }
  let(:connector) { create(:organization_connector, :aixle_flow, organization: organization) }
  let(:attribution) { { user_id: nil, project_id: nil, repository_id: nil } }
  let(:resource) { flow_resource }

  def map(record, resource_attributes: resource)
    described_class.call(record: record, resource_attributes: resource_attributes,
                         attribution: attribution, connector: connector)
  end

  describe "agent type -> tool name" do
    {
      "claude_code" => "claude_code", "codex" => "codex", "gemini_cli" => "gemini_cli",
      "kiro_cli" => "kiro", "cursor_cli" => "cursor", "copilot_cli" => "copilot_cli",
      "grok" => "grok", "antigravity_cli" => "antigravity", "foo_cli" => "custom"
    }.each do |agent, tool|
      it "maps #{agent} to #{tool}" do
        row = map(flow_record, resource_attributes: flow_resource("aixle_flow.agent.type" => agent))

        expect(row[:tool_name]).to eq(tool)
      end
    end

    it "keeps the raw agent type for an unknown one" do
      row = map(flow_record, resource_attributes: flow_resource("aixle_flow.agent.type" => "foo_cli"))

      expect(row[:metadata]["aixle_flow_agent_type"]).to eq("foo_cli")
    end
  end

  describe "values" do
    it "maps a full record" do
      uid = SecureRandom.uuid.upcase
      row = map(flow_record("aixle_flow.llm_call.id" => uid))

      expect(row).to include(
        unique_value: uid.downcase, event_type: "api_request", model: "claude-sonnet-4-6",
        tokens_in: 1000, tokens_out: 500, tokens_total: 1500, duration_ms: 1200,
        cost_source: "client"
      )
      expect(row[:cost_usd]).to eq(BigDecimal("0.0123"))
      expect(row[:occurred_at]).to be_within(2.seconds).of(Time.current)
    end

    it "keeps omitted tokens nil, never 0" do
      row = map(flow_record("aixle_flow.usage.input_tokens" => nil, "aixle_flow.usage.output_tokens" => nil))

      expect(row.values_at(:tokens_in, :tokens_out, :tokens_total, :cache_read_tokens, :cache_write_tokens)).to all(be_nil)
    end

    it "parses int64 strings" do
      row = map(flow_record("aixle_flow.usage.input_tokens" => 123))

      expect(row[:tokens_in]).to eq(123)
    end

    it "rejects negative, non-numeric and fractional counts" do
      [ -1, "abc", 1.5 ].each do |bad|
        expect { map(flow_record("aixle_flow.usage.output_tokens" => bad)) }
          .to raise_error(described_class::Invalid), "expected #{bad.inspect} to be rejected"
      end
    end

    it "rejects a negative cost and a non-numeric duration" do
      expect { map(flow_record("aixle_flow.cost.usd" => -0.5)) }.to raise_error(described_class::Invalid)
      expect { map(flow_record("aixle_flow.duration_ms" => "fast")) }.to raise_error(described_class::Invalid)
    end

    it "stores a model outside the allowed format as unknown" do
      row = map(flow_record("gen_ai.request.model" => "my model!"))

      expect(row[:model]).to eq("unknown")
    end
  end

  describe "validation" do
    it "rejects a wrong event name, a non-UUID id and a missing model" do
      expect { map(flow_record("event.name" => "other")) }.to raise_error(described_class::Invalid, /event.name/)
      expect { map(flow_record("aixle_flow.llm_call.id" => "nope")) }.to raise_error(described_class::Invalid, /UUID/)
      expect { map(flow_record("gen_ai.request.model" => " ")) }.to raise_error(described_class::Invalid, /model/)
    end

    it "accepts the literal unknown model" do
      expect(map(flow_record("gen_ai.request.model" => "unknown"))[:model]).to eq("unknown")
    end

    it "rejects timestamps more than 5 minutes ahead or older than 90 days" do
      expect { map(flow_record({}, at: 10.minutes.from_now)) }.to raise_error(described_class::Invalid, /future/)
      expect { map(flow_record({}, at: 91.days.ago)) }.to raise_error(described_class::Invalid, /90 days/)
      expect { map(flow_record({}, at: 4.minutes.from_now)) }.not_to raise_error
    end

    it "rejects a timestamp that does not parse" do
      record = flow_record.merge("timeUnixNano" => "soon")

      expect { map(record) }.to raise_error(described_class::Invalid, /timeUnixNano/)
    end
  end

  describe "cost by basis" do
    let(:tokens) { { "aixle_flow.usage.input_tokens" => 1_000_000, "aixle_flow.usage.output_tokens" => 0 } }

    it "keeps reported and credits cost as sent (client)" do
      %w[reported credits].each do |basis|
        row = map(flow_record(tokens.merge("aixle_flow.cost.usd" => 9.0, "aixle_flow.cost.basis" => basis)))

        expect([ row[:cost_usd], row[:cost_source] ]).to eq([ BigDecimal("9.0"), "client" ])
        expect(row[:metadata]["aixle_flow_cost_basis"]).to eq(basis)
      end
    end

    it "re-prices a priced record when the model is in our table" do
      row = map(flow_record(tokens.merge("gen_ai.request.model" => "claude-sonnet-4-6",
                                         "aixle_flow.cost.usd" => 99.0, "aixle_flow.cost.basis" => "priced")))

      expect(row[:cost_usd]).to eq(BigDecimal("3.0"))
      expect(row[:cost_source]).to eq("server_estimated")
    end

    it "keeps Flow's value for a priced record on a model we do not know" do
      row = map(flow_record(tokens.merge("gen_ai.request.model" => "totally-made-up",
                                         "aixle_flow.cost.usd" => 7.0, "aixle_flow.cost.basis" => "priced")))

      expect([ row[:cost_usd], row[:cost_source] ]).to eq([ BigDecimal("7.0"), "client" ])
    end

    it "prices a record with no cost when tokens and model are known" do
      row = map(flow_record(tokens.merge("aixle_flow.cost.usd" => nil, "aixle_flow.cost.basis" => "unknown")))

      expect(row[:cost_usd]).to eq(BigDecimal("3.0"))
      expect(row[:cost_source]).to eq("server_estimated")
    end

    it "leaves cost nil without tokens" do
      row = map(flow_record("aixle_flow.usage.input_tokens" => nil, "aixle_flow.usage.output_tokens" => nil,
                            "aixle_flow.cost.usd" => nil, "aixle_flow.cost.basis" => "unknown"))

      expect(row[:cost_usd]).to be_nil
    end

    it "never prices model unknown, but keeps a cost Flow sent" do
      none = map(flow_record(tokens.merge("gen_ai.request.model" => "unknown", "aixle_flow.cost.usd" => nil)))
      sent = map(flow_record(tokens.merge("gen_ai.request.model" => "unknown", "aixle_flow.cost.usd" => 2.5,
                                          "aixle_flow.cost.basis" => "unknown")))

      expect(none[:cost_usd]).to be_nil
      expect(sent[:cost_usd]).to eq(BigDecimal("2.5"))
    end
  end

  describe "metadata" do
    it "carries the allow-listed Flow keys and never a session_id key" do
      row = map(flow_record("aixle_flow.step_run.id" => "step-1", "aixle_flow.credential.kind" => "api_key"))

      expect(row[:metadata]).to include(
        "aixle_flow_session_id" => "sess-1", "aixle_flow_session_type" => "workflow",
        "aixle_flow_workflow_run_id" => "wr-1", "aixle_flow_step_run_id" => "step-1",
        "aixle_flow_company_id" => "company-1", "aixle_flow_project_id" => "flow-proj-1",
        "aixle_flow_project_name" => "Flow Project", "aixle_flow_credential_kind" => "api_key",
        "aixle_flow_gen_ai_provider" => "anthropic"
      )
      expect(row[:metadata]).not_to have_key("session_id")
    end

    it "cannot be overridden by client attributes for the server-stamped keys" do
      row = map(flow_record("source_partner" => "evil", "aixle_flow_deployment_id" => "evil", "session_id" => "x"))

      expect(row[:metadata]["source_partner"]).to eq("aixle_flow")
      expect(row[:metadata]["aixle_flow_deployment_id"]).to eq(connector.config["flow_deployment_id"])
      expect(row[:metadata]).not_to have_key("session_id")
    end

    it "truncates long strings to 512 characters" do
      row = map(flow_record, resource_attributes: flow_resource("aixle_flow.project.name" => "p" * 2000))

      expect(row[:metadata]["aixle_flow_project_name"].length).to eq(512)
    end
  end
end
