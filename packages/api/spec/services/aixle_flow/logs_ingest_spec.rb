# frozen_string_literal: true

require "rails_helper"

RSpec.describe AixleFlow::LogsIngest do
  let(:organization) { create(:organization) }
  let(:connector) { create(:organization_connector, :aixle_flow, organization: organization) }
  let(:member) { create(:user) }
  let(:project) { create(:project, organization: organization) }

  before do
    create(:organization_membership, user: member, organization: organization, role: "member")
    # Content scan (FLOW-fix): the bundle store and the job are infrastructure.
    allow(RawEventStore).to receive(:ensure_bucket_exists!)
    allow(RawEventStore).to receive(:store).and_return("raw/bundle")
    allow(AixleFlow::ContentScanJob).to receive(:perform_async)
  end

  def ingest(resource_log, conn = connector)
    described_class.call(connector: conn, resource_log: resource_log)
  end

  def events(org = organization)
    ToolEvent.where(organization_id: org.id, ingest_channel: "partner").order(:occurred_at)
  end

  describe "a 3-record session chunk (fixture)" do
    let(:chunk) { session_chunk_fixture(email: member.email.upcase, project_id: project.id) }

    it "stores 3 events with the right tool, tokens, cost, member and project" do
      result = ingest(chunk["resourceLogs"].first)

      expect(result).to eq(accepted: 3, rejected: 0, skipped: 0, errors: [])
      stored = events.index_by { |e| e.metadata["aixle_flow.llm_call.id"] }
      first = stored["11111111-1111-4111-8111-111111111111"]
      expect(first).to have_attributes(
        tool_name: "claude_code", event_type: "api_request", model: "claude-sonnet-4-6",
        tokens_in: 1000, tokens_out: 500, tokens_total: 1500, cache_read_tokens: 200, cache_write_tokens: 100,
        duration_ms: 1200, user_id: member.id, project_id: project.id,
        ingest_channel: "partner", cost_source: "client", principal_resolution: "native"
      )
      expect(first.cost_usd).to eq(BigDecimal("0.0123"))
      expect(first.metadata).to include("source_partner" => "aixle_flow", "aixle_flow_cost_basis" => "reported")
    end

    it "prices the record without a cost (tokens and model known)" do
      ingest(chunk["resourceLogs"].first)
      priced = events.find { |e| e.metadata["aixle_flow.llm_call.id"].start_with?("2222") }

      expect(priced.cost_source).to eq("server_estimated")
      expect(priced.cost_usd).to be > 0
      expect(priced.cache_read_tokens).to be_nil
    end

    it "re-prices a priced record for a model in our table" do
      ingest(chunk["resourceLogs"].first)
      repriced = events.find { |e| e.metadata["aixle_flow.llm_call.id"].start_with?("3333") }

      expect(repriced.cost_source).to eq("server_estimated")
      expect(repriced.cost_usd).not_to eq(BigDecimal("0.0005"))
    end

    it "re-ingesting the same chunk keeps 3 events and updates the fields" do
      ingest(chunk["resourceLogs"].first)
      chunk["resourceLogs"].first["scopeLogs"].first["logRecords"].first["attributes"].each do |a|
        a["value"] = { "intValue" => "4242" } if a["key"] == "aixle_flow.usage.input_tokens"
      end

      expect { ingest(chunk["resourceLogs"].first) }.not_to change { events.count }.from(3)
      expect(events.find { |e| e.metadata["aixle_flow.llm_call.id"].start_with?("1111") }.tokens_in).to eq(4242)
    end
  end

  describe "billing projection" do
    it "enqueues a debounced projection when the chunk stored records" do
      allow(BillingProjectionJob).to receive(:enqueue_debounced)

      ingest(session_chunk_fixture(email: member.email, project_id: project.id)["resourceLogs"].first)

      expect(BillingProjectionJob).to have_received(:enqueue_debounced).with(organization.id)
    end

    it "does not enqueue when every record is rejected" do
      allow(BillingProjectionJob).to receive(:enqueue_debounced)
      log = flow_resource_log(records: [ flow_record("event.name" => "other") ])

      ingest(log)

      expect(BillingProjectionJob).not_to have_received(:enqueue_debounced)
    end
  end

  describe "chunk-level checks" do
    it "rejects a wrong service.name, a missing agent type and a missing session id" do
      [
        { "service.name" => "other" }, { "aixle_flow.agent.type" => "" }, { "aixle_flow.session.id" => nil }
      ].each do |override|
        log = flow_resource_log(records: [ flow_record ], resource: override)

        expect { ingest(log) }.to raise_error(described_class::ChunkRejected)
      end
      expect(events.count).to eq(0)
    end

    it "stores an unknown agent type as custom with the raw value" do
      log = flow_resource_log(records: [ flow_record ], resource: { "aixle_flow.agent.type" => "foo_cli" })

      expect(ingest(log)[:accepted]).to eq(1)
      expect(events.first).to have_attributes(tool_name: "custom")
      expect(events.first.metadata["aixle_flow_agent_type"]).to eq("foo_cli")
    end
  end

  describe "record-level checks" do
    it "rejects one bad record and stores the others" do
      log = flow_resource_log(records: [ flow_record, flow_record("aixle_flow.llm_call.id" => "bad"), flow_record ])

      result = ingest(log)

      expect(result).to include(accepted: 2, rejected: 1)
      expect(result[:errors]).to eq([ { index: 1, reason: "aixle_flow.llm_call.id is not a UUID" } ])
      expect(events.count).to eq(2)
    end

    it "rejects a record older than 90 days" do
      log = flow_resource_log(records: [ flow_record({}, at: 91.days.ago), flow_record ])

      expect(ingest(log)).to include(accepted: 1, rejected: 1)
    end

    it "stores a call id sent twice in one chunk once (case-insensitive, last wins)" do
      uid = SecureRandom.uuid
      log = flow_resource_log(records: [
        flow_record("aixle_flow.llm_call.id" => uid, "aixle_flow.usage.input_tokens" => 1),
        flow_record("aixle_flow.llm_call.id" => uid.upcase, "aixle_flow.usage.input_tokens" => 2)
      ])

      expect(ingest(log)).to include(accepted: 1, rejected: 0)
      expect(events.pluck(:tokens_in)).to eq([ 2 ])
    end

    it "returns zero counts for a chunk without records" do
      expect(ingest(flow_resource_log(records: []))).to eq(accepted: 0, rejected: 0, skipped: 0, errors: [])
    end
  end

  describe "null tokens" do
    it "stores a cost-only row (Kiro) with NULL tokens and keeps them NULL on re-send" do
      record = flow_record("aixle_flow.usage.input_tokens" => nil, "aixle_flow.usage.output_tokens" => nil,
                           "aixle_flow.cost.usd" => 0.4, "aixle_flow.cost.basis" => "credits")
      log = flow_resource_log(records: [ record ], resource: { "aixle_flow.agent.type" => "kiro_cli" })

      2.times { ingest(log) }

      expect(events.count).to eq(1)
      expect(events.first).to have_attributes(
        tool_name: "kiro", tokens_in: nil, tokens_out: nil, tokens_total: nil,
        cache_read_tokens: nil, cache_write_tokens: nil
      )
      expect(events.first.cost_usd).to eq(BigDecimal("0.4"))
    end
  end

  describe "attribution" do
    it "stores an email of no member unattributed" do
      log = flow_resource_log(records: [ flow_record ], resource: { "user.email" => "nobody@example.com" })

      expect(ingest(log)[:accepted]).to eq(1)
      expect(events.first).to have_attributes(user_id: nil, principal_resolution: "unresolved")
    end

    it "logs why a chunk is Untracked, without the address (task 09)" do
      logged = []
      allow(Rails.logger).to receive(:info).and_call_original
      allow(Rails.logger).to receive(:info).with(/chunk_untracked/) { |line| logged << line }

      ingest(flow_resource_log(records: [ flow_record ], resource: { "user.email" => "nobody@example.com" }))
      ingest(flow_resource_log(records: [ flow_record ], resource: { "user.email" => nil }))
      ingest(flow_resource_log(records: [ flow_record ], resource: { "user.email" => member.email }))

      expect(logged.size).to eq(2)
      expect(logged.first).to include("user_email=not_a_tracked_member", "connector_id=#{connector.id}", 'flow_session_id="sess-1"')
      expect(logged.last).to include("user_email=missing")
      expect(logged.join).not_to include("nobody@example.com")
    end

        it "does not attribute a viewer, or a member of another org only" do
      viewer = create(:user)
      create(:organization_membership, user: viewer, organization: organization, role: "viewer")
      outsider = create(:user)
      create(:organization_membership, user: outsider, organization: create(:organization), role: "member")

      [ viewer, outsider ].each do |user|
        ingest(flow_resource_log(records: [ flow_record ], resource: { "user.email" => user.email }))
      end

      expect(events.pluck(:user_id)).to eq([ nil, nil ])
    end

    it "ignores insights.project.id of another org, an archived project or a malformed value" do
      foreign = create(:project)
      archived = create(:project, organization: organization, is_active: false)

      [ foreign.id, archived.id, "not-a-uuid" ].each do |value|
        ingest(flow_resource_log(records: [ flow_record ], resource: { "insights.project.id" => value }))
      end

      expect(events.pluck(:project_id)).to eq([ nil, nil, nil ])
    end

    it "falls back to the repository for a bad project id" do
      repository = create(:repository, project: project, organization: organization,
                                       url: "https://github.com/acme/widgets", full_name: "acme/widgets",
                                       organization_connector: create(:organization_connector, organization: organization))
      log = flow_resource_log(records: [ flow_record ], resource: {
        "insights.project.id" => SecureRandom.uuid, "vcs.repository.url.full" => "https://github.com/acme/widgets.git"
      })

      ingest(log)

      expect(events.first).to have_attributes(project_id: project.id, repository_id: repository.id)
    end

    it "refreshes user, project, principal_resolution and cost_source when attribution changed" do
      record = flow_record
      log = ->(res) { flow_resource_log(records: [ record ], resource: res) }
      ingest(log.call({}))
      expect(events.first).to have_attributes(user_id: nil, project_id: nil, principal_resolution: "unresolved")

      ingest(log.call("user.email" => member.email, "insights.project.id" => project.id))

      expect(events.count).to eq(1)
      expect(events.first).to have_attributes(user_id: member.id, project_id: project.id, principal_resolution: "native")
    end
  end

  describe "dedup" do
    it "updates the same row after tool_name changed instead of inserting" do
      record = flow_record
      log = flow_resource_log(records: [ record ])
      ingest(log)
      ToolEvent.where(organization_id: organization.id).update_all(tool_name: "custom")

      expect { ingest(log) }.not_to change { ToolEvent.where(organization_id: organization.id).count }
      expect(ToolEvent.find_by(organization_id: organization.id).tool_name).to eq("custom")
    end

    it "keeps the same call id from two organizations as two rows" do
      other_org = create(:organization)
      other = create(:organization_connector, :aixle_flow, organization: other_org)
      log = flow_resource_log(records: [ flow_record ])

      ingest(log)
      ingest(log, other)

      expect(events.count).to eq(1)
      expect(events(other_org).count).to eq(1)
    end
  end

  it "never calls ToolEvents::Upsert" do
    expect(ToolEvents::Upsert).not_to receive(:new)
    expect(ToolEvents::Upsert).not_to receive(:call)

    ingest(flow_resource_log(records: [ flow_record ]))
  end

  describe "raw agent OTLP (FLOW-fix)" do
    let(:raw_chunk) { raw_claude_code_fixture(email: member.email, project_id: project.id) }
    let(:raw_log) { raw_chunk["resourceLogs"].first }

    def raw_events
      events.where("metadata->>'aixle_flow_ingest_format' = 'raw_otlp'")
    end

    it "stores the Claude Code records of the chunk, usage and non-usage, in one batch" do
      result = ingest(raw_log)

      # rec-body-1 (api_request_body: untyped, no usage) is skipped by design and not counted
      # on the connection (FLOW-358).
      expect(result).to eq(accepted: 3, rejected: 0, skipped: 1, errors: [])
      expect(connector.reload.skipped_summary).to be_nil
      by_id = raw_events.index_by { |e| e.metadata["aixle_flow.record.id"] }
      expect(by_id["rec-api-1"]).to have_attributes(
        tool_name: "claude_code", event_type: "api_request", model: "claude-sonnet-4-6",
        tokens_in: 1200, tokens_out: 340, cache_read_tokens: 9000, cache_write_tokens: 150,
        cost_source: "client", user_id: member.id, project_id: project.id, prompt_id: "p-1",
        ingest_channel: "partner"
      )
      expect(by_id["rec-api-1"].cost_usd).to eq(BigDecimal("0.0213"))
      expect(by_id["rec-prompt-1"]).to have_attributes(event_type: "user_prompt", tokens_in: nil, cost_usd: nil)
      expect(by_id["rec-tool-1"]).to have_attributes(event_type: "tool_use")
      expect(by_id).not_to have_key("rec-body-1")
    end

    it "stores no content and no record-level identity" do
      ingest(raw_log)

      stored = raw_events.map { |e| e.metadata.to_json }.join
      expect(stored).not_to include("secret plans", "sk-live-123", "cat .env", "shared-login@acme.example", "x" * 300)
      expect(raw_events.flat_map { |e| e.metadata.keys }).not_to include(
        "prompt", "prompt_text", "body", "request_body", "tool_input", "tool_parameters", "user.email", "response_text"
      )
    end

    it "attributes by the resource user.email, not the record's shared login" do
      create(:user, email: "shared-login@acme.example").tap do |shared|
        create(:organization_membership, user: shared, organization: organization, role: "member")
      end

      ingest(raw_log)

      expect(raw_events.pluck(:user_id).uniq).to eq([ member.id ])
    end

    it "leaves a viewer's rows Untracked" do
      viewer = create(:user)
      create(:organization_membership, user: viewer, organization: organization, role: "viewer")

      ingest(raw_claude_code_fixture(email: viewer.email, project_id: project.id)["resourceLogs"].first)

      expect(raw_events.pluck(:user_id).uniq).to eq([ nil ])
    end

    it "prefers insights.project.id over the repository" do
      other = create(:project, organization: organization)
      allow(Repositories::RemoteResolver).to receive(:new).and_return(double(call: build_stubbed(:repository, project_id: other.id)))

      ingest(raw_log)

      expect(raw_events.pluck(:project_id).uniq).to eq([ project.id ])
    end

    it "does not duplicate a re-sent chunk and updates rows in place" do
      ingest(raw_log)
      ids = raw_events.pluck(:id).sort

      expect { ingest(raw_log) }.not_to change { raw_events.count }
      expect(raw_events.pluck(:id).sort).to eq(ids)
      expect(ConnectorEventDedup.where(organization_id: organization.id, unique_key: "aixle_flow.record.id").count).to eq(3)
    end

    it "stores Flow-made and raw records of one chunk side by side" do
      log = raw_resource_log(records: [
        flow_record,
        raw_record("api_request", "model" => "claude-sonnet-4-6", "input_tokens" => 10, "output_tokens" => 5, "cost_usd" => 0.001)
      ])

      expect(ingest(log)).to include(accepted: 2, rejected: 0)
      expect(events.count).to eq(2)
      expect(events.where("metadata ? 'aixle_flow.llm_call.id'").count).to eq(1)
      expect(raw_events.count).to eq(1)
    end

    it "skips, and does not store, records in a format Insights does not parse" do
      log = raw_resource_log(
        records: [ raw_record("copilot.turn", "prompt" => "hi", "input_tokens" => 3) ],
        resource: { "aixle_flow.agent.type" => "copilot_cli", "aixle_flow.agent.service.name" => "github-copilot" }
      )
      allow(Rails.logger).to receive(:info).and_call_original

      expect(ingest(log)).to eq(accepted: 0, rejected: 0, skipped: 1, errors: [])
      expect(events.count).to eq(0)
      expect(Rails.logger).to have_received(:info).with(/event=raw_records_skipped .*agent_type="copilot_cli" .*count=1/)
      # FLOW-358: the owner sees what Insights cannot read.
      expect(connector.reload.skipped_summary).to include(count: 1, reason: "unsupported_runtime: copilot_cli")
    end

    it "refuses a raw record without aixle_flow.record.id and keeps the others" do
      bad = raw_record("user_prompt", "prompt_length" => 3)
      bad["attributes"].reject! { |a| a["key"] == "aixle_flow.record.id" }

      result = ingest(raw_resource_log(records: [ raw_record("user_prompt", "prompt_length" => 2), bad ]))

      expect(result).to include(accepted: 1, rejected: 1)
      expect(result[:errors]).to eq([ { index: 1, reason: "aixle_flow.record.id missing" } ])
    end

    it "parses Codex's own records and prices its usage" do
      chunk = raw_codex_fixture(email: member.email)

      result = ingest(chunk["resourceLogs"].first)

      expect(result).to include(rejected: 0)
      usage = raw_events.find_by(event_type: "api_request")
      expect(usage).to have_attributes(tool_name: "codex", user_id: member.id, cost_source: "server_estimated")
      expect(usage.tokens_in).to be_positive
    end

    it "starts the content scan for the prompt records, with their written event ids (FLOW-fix)" do
      captured = nil
      allow(AixleFlow::ContentScan).to receive(:call) { |**kwargs| captured = kwargs }

      ingest(raw_log)

      prompt_event = raw_events.find { |e| e.metadata["aixle_flow.record.id"] == "rec-prompt-1" }
      expect(captured[:scans].keys).to eq([ "rec-prompt-1" ])
      expect(captured[:scans]["rec-prompt-1"][:payload]["metadata"]).to include("prompt_text" => a_string_including("Refactor"))
      expect(captured[:tool_event_ids]["rec-prompt-1"]).to eq(prompt_event.id)
      expect(prompt_event.metadata.to_json).not_to include("Refactor the billing module")
    end

    it "enqueues the billing projection" do
      expect(BillingProjectionJob).to receive(:enqueue_debounced).with(organization.id)

      ingest(raw_log)
    end
  end
  describe "Grok and Antigravity relayed by Flow (FLOW-358)" do
    def grok_record(event, attrs = {}, id:)
      raw_record("ignored", attrs, record_id: id).tap do |rec|
        rec["attributes"].reject! { |a| a["key"] == "event.name" }
        rec["eventName"] = "grok_code.#{event}"
      end
    end

    def antigravity_hook(name, payload, id:)
      raw_record(name, {}, record_id: id).merge("body" => { "stringValue" => payload.to_json })
    end

    it "stores Grok activity without usage, leaves its api_request to the proxy record, and scans the prompt" do
      captured = nil
      allow(AixleFlow::ContentScan).to receive(:call) { |**kwargs| captured = kwargs }
      log = raw_resource_log(
        records: [
          grok_record("user_prompt", { "prompt" => "ship it with my key", "prompt.id" => "p-1" }, id: "g-prompt"),
          grok_record("api_request", { "model" => "grok-4", "input_tokens" => 500, "output_tokens" => 40,
                                       "cost_usd_micros" => 900 }, id: "g-api"),
          grok_record("tool_result", { "tool_name" => "bash", "tool_input" => "ls" }, id: "g-tool")
        ],
        resource: { "aixle_flow.agent.type" => "grok", "aixle_flow.agent.service.name" => "grok-cli",
                    "user.email" => member.email }
      )

      expect(ingest(log)).to eq(accepted: 2, rejected: 0, skipped: 1, errors: [])
      expect(events.pluck(:event_type)).to contain_exactly("user_prompt", "tool_use")
      expect(events.pluck(:tool_name).uniq).to eq([ "grok" ])
      expect(events.pluck(:tokens_in, :tokens_out, :cost_usd).flatten.compact).to be_empty
      expect(captured[:scans].keys).to eq([ "g-prompt" ])
      expect(events.map(&:metadata).to_json).not_to include("ship it with my key")
      expect(connector.reload.skipped_summary).to be_nil
    end

    it "counts each Grok call once: usage from the proxy reply, activity from grok_code.* (FLOW-358 task 03)" do
      activity = raw_resource_log(
        records: [ grok_record("api_request", { "model" => "grok-4.5", "input_tokens" => 1_000, "output_tokens" => 200 }, id: "g-api"),
                   grok_record("user_prompt", { "prompt" => "hi" }, id: "g-prompt") ],
        resource: { "aixle_flow.agent.type" => "grok", "aixle_flow.agent.service.name" => "grok-cli", "user.email" => member.email }
      )
      body = { model: "grok-4.5", usage: { prompt_tokens: 1_000, completion_tokens: 200,
                                           prompt_tokens_details: { cached_tokens: 400 }, cost_in_usd_ticks: 12_340_000 } }.to_json
      proxy = session_records_log([ proxy_entry_record(body, id: "p-1"),
                                    proxy_entry_record(body, direction: "request", id: "p-req") ],
                                  agent_type: "grok", service_name: "aixle-flow-proxy", email: member.email)

      ingest(activity)
      expect(ingest(proxy)).to eq(accepted: 1, rejected: 0, skipped: 1, errors: [])
      2.times { ingest(proxy) } # Flow re-sends

      usage = events.where(event_type: "api_request")
      expect(usage.count).to eq(1)
      expect(usage.first).to have_attributes(tool_name: "grok", tokens_in: 600, tokens_out: 200, cache_read_tokens: 400,
                                             cost_usd: BigDecimal("0.001234"), user_id: member.id)
      expect(events.where(event_type: "user_prompt").count).to eq(1)
      expect(connector.reload.skipped_summary).to be_nil
    end

    it "counts Antigravity usage from its transcript, once, alongside the hook activity (FLOW-358 task 04)" do
      lines = Rails.root.join("spec/fixtures/aixle_flow/antigravity_transcript.jsonl").read.lines.map(&:strip)
      log = session_records_log(
        lines.each_with_index.map do |line, i|
          session_line_record("aixle_flow.transcript", line, log_name: "c0ffee.transcript.jsonl", id: "t-#{i}", at: (10 - i).minutes.ago)
        end,
        agent_type: "antigravity_cli", service_name: "aixle-flow-transcript", email: member.email
      )

      captured = []
      allow(AixleFlow::ContentScan).to receive(:call) { |**kwargs| captured << kwargs }

      # Two calls, and the reply of the second (its `content`, task 09).
      expect(ingest(log)).to eq(accepted: 3, rejected: 0, skipped: 2, errors: [])
      ingest(log) # Flow re-sends

      reply = events.find_by(event_type: "assistant_response")
      expect(reply).to have_attributes(tool_name: "antigravity", tokens_in: nil, cost_usd: nil, user_id: member.id)
      expect(reply.metadata.to_json).not_to include("DONE")
      scan = captured.first[:scans].values.sole
      expect(scan[:payload]["metadata"]).to include("assistant_text" => "DONE")
      expect(captured.first[:tool_event_ids][scan[:row][:unique_value]]).to eq(reply.id)

      usage = events.where(event_type: "api_request")
      expect(usage.count).to eq(2)
      expect(usage.sum(:tokens_in)).to eq(10_353 + 2_304)
      expect(usage.sum(:cache_read_tokens)).to eq(8_312)
      expect(usage.pluck(:user_id).uniq).to eq([ member.id ])
      expect(connector.reload.skipped_summary).to be_nil
    end

    describe "Kiro session cost (FLOW-358 task 05)" do
      def credit_line(total, at:, session: "sess_ab12", log: "messages")
        line = { timestamp: at.utc.iso8601(3),
                 payload: { type: "session_metadata", key: "creditSplit", value: { main: total, delegated: 0, auxiliary: 0 } } }
        session_line_record("aixle_flow.transcript", line, log_name: "#{session}.#{log}.jsonl", id: "#{session}-#{total}", at: at)
      end

      def kiro_log(records)
        session_records_log(records, agent_type: "kiro_cli", service_name: "aixle-flow-transcript", email: member.email)
      end

      def session_cost(session = "sess_ab12")
        events.find { |e| e.metadata["kiro_session_id"] == session }
      end

      it "keeps the highest total, whatever the order and however often Flow sends it" do
        ingest(kiro_log([ credit_line(3, at: 9.minutes.ago), credit_line(7, at: 6.minutes.ago) ]))
        ingest(kiro_log([ credit_line(5, at: 7.minutes.ago) ]))  # an older line arrives late
        ingest(kiro_log([ credit_line(7, at: 6.minutes.ago) ]))  # a re-send

        expect(events.where(tool_name: "kiro").count).to eq(1)
        expect(session_cost.metadata["kiro_credits_total"]).to eq(7.0)
        expect(session_cost.cost_usd).to eq(BigDecimal("7") * BigDecimal(OtelEvents::KiroEventBuilder::USD_PER_INCLUDED_CREDIT.to_s))
      end

      it "grows when a restored Flow session continues the Kiro session, and keeps sessions apart" do
        ingest(kiro_log([ credit_line(4, at: 9.minutes.ago) ]))
        ingest(kiro_log([ credit_line(12, at: 2.minutes.ago), credit_line(2, at: 1.minute.ago, session: "sess_cd34") ]))

        expect(session_cost.metadata["kiro_credits_total"]).to eq(12.0)
        expect(session_cost("sess_cd34").metadata["kiro_credits_total"]).to eq(2.0)
        expect(events.where(tool_name: "kiro").count).to eq(2)
        expect(connector.reload.skipped_summary).to be_nil
      end

      it "takes the highest total inside one chunk, even out of order" do
        ingest(kiro_log([ credit_line(9, at: 3.minutes.ago), credit_line(6, at: 4.minutes.ago) ]))

        expect(session_cost.metadata["kiro_credits_total"]).to eq(9.0)
      end
    end

    it "stores the Antigravity prompt and tool calls from hooks, without usage" do
      base = { "conversationId" => "c-1", "modelName" => "gemini-3-pro", "lastUserInput" => "add tests" }
      log = raw_resource_log(
        records: [
          antigravity_hook("SessionStart", base, id: "a-start"),
          antigravity_hook("PreInvocation", base.merge("invocationNum" => 0), id: "a-inv0"),
          antigravity_hook("PreToolUse", base.merge("toolCall" => { "name" => "run_command" }), id: "a-pre"),
          antigravity_hook("PostToolUse", base.merge("toolCall" => { "name" => "run_command" }, "error" => ""), id: "a-post"),
          antigravity_hook("Stop", base.merge("terminationReason" => "NO_TOOL_CALL"), id: "a-stop")
        ],
        resource: { "aixle_flow.agent.type" => "antigravity_cli", "aixle_flow.agent.service.name" => "antigravity-cli",
                    "user.email" => member.email }
      )

      expect(ingest(log)).to eq(accepted: 2, rejected: 0, skipped: 3, errors: [])
      expect(events.pluck(:event_type)).to contain_exactly("user_prompt", "tool_use")
      expect(events.pluck(:tool_name).uniq).to eq([ "antigravity" ])
      expect(events.pluck(:model).uniq).to eq([ "gemini-3-pro" ])
      expect(events.pluck(:tokens_in).compact).to be_empty
      expect(connector.reload.skipped_summary).to be_nil
    end

    it "gives Gemini CLI's reply its own event, the usage staying on the call (task 10, staging 2026-12-07)" do
      captured = nil
      allow(AixleFlow::ContentScan).to receive(:call) { |**kwargs| captured = kwargs }
      reply_json = [ { candidates: [ { content: { parts: [ { text: "thinking", thought: true }, { text: "Hello! Ping acknowledged." } ] } } ] } ].to_json
      log = raw_resource_log(
        records: [ raw_record("gemini_cli.api_response", { "model" => "gemini-3.6-flash", "input_token_count" => 11_881,
                                                            "output_token_count" => 20, "response_text" => reply_json },
                              record_id: "gem-1") ],
        resource: { "aixle_flow.agent.type" => "gemini_cli", "aixle_flow.agent.service.name" => "gemini-cli",
                    "user.email" => member.email }
      )

      expect(ingest(log)).to eq(accepted: 2, rejected: 0, skipped: 0, errors: [])
      call = events.find_by(event_type: "api_request")
      reply = events.find_by(event_type: "assistant_response")
      expect(call).to have_attributes(tokens_in: 11_881, tokens_out: 20)
      expect(reply).to have_attributes(tool_name: "gemini_cli", model: "gemini-3.6-flash", tokens_in: nil, cost_usd: nil)
      expect(captured[:scans].keys).to eq([ "gem-1:response" ])
      expect(captured[:scans]["gem-1:response"][:payload]["metadata"]["assistant_text"]).to eq("Hello! Ping acknowledged.")
      expect(captured[:tool_event_ids]["gem-1:response"]).to eq(reply.id)
      expect(events.map(&:metadata).to_json).not_to include("Ping acknowledged")
    end

        it "stores Kiro's prompt and tool calls from hooks, without usage (task 09, staging 2026-12-07)" do
      captured = nil
      allow(AixleFlow::ContentScan).to receive(:call) { |**kwargs| captured = kwargs }
      base = { "session_id" => "kiro-s-1", "cwd" => "/workspace/secret-repo" }
      log = raw_resource_log(
        records: [
          antigravity_hook("SessionStart", base.merge("hook_event_name" => "SessionStart"), id: "k-start"),
          antigravity_hook("UserPromptSubmit", base.merge("hook_event_name" => "UserPromptSubmit",
                                                          "prompt" => "rotate the key AKIA0000"), id: "k-prompt"),
          antigravity_hook("PreToolUse", base.merge("tool_name" => "shell", "tool_input" => { "command" => "ls" }), id: "k-pre"),
          antigravity_hook("PostToolUse", base.merge("tool_name" => "shell", "tool_input" => { "command" => "ls" },
                                                     "tool_response" => { "success" => false, "result" => [ "denied" ] }), id: "k-post"),
          antigravity_hook("Stop", base, id: "k-stop"),
          antigravity_hook("SessionEnd", base, id: "k-end")
        ],
        resource: { "aixle_flow.agent.type" => "kiro_cli", "aixle_flow.agent.service.name" => "kiro-cli",
                    "user.email" => member.email }
      )

      expect(ingest(log)).to eq(accepted: 2, rejected: 0, skipped: 4, errors: [])
      expect(events.pluck(:event_type)).to contain_exactly("user_prompt", "tool_use")
      expect(events.pluck(:tool_name, :user_id).uniq).to eq([ [ "kiro", member.id ] ])
      expect(events.pluck(:tokens_in, :cost_usd).flatten.compact).to be_empty
      expect(events.find_by(event_type: "tool_use").metadata).to include("tool_name" => "shell", "tool_failed" => true,
                                                                       "kiro_session_id" => "kiro-s-1")
      expect(events.map(&:metadata).to_json).not_to include("AKIA0000", "secret-repo", "denied")
      expect(captured[:scans].transform_values { |scan| scan[:payload]["metadata"].slice("prompt_text") })
        .to eq("k-prompt" => { "prompt_text" => "rotate the key AKIA0000" })
      expect(connector.reload.skipped_summary).to be_nil
    end
  end
end
