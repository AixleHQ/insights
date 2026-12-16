# frozen_string_literal: true

require "rails_helper"

RSpec.describe RiskAlertsQuery do
  let(:organization) { create(:organization) }
  let(:other_org)    { create(:organization) }
  let(:user)         { create(:user) }

  def run(time_range: nil, project_id: nil)
    described_class.new(organization: organization, time_range: time_range, project_id: project_id).call
  end

  def tool_row(result, tool_name)
    result.find { |r| r[:toolName] == tool_name }
  end

  context "when events have risky audit_logs" do
    let!(:event) do
      create(:tool_event, organization: organization, user: user,
             tool_name: "claude_code", tokens_in: 1000, tokens_out: 500, cost_usd: 2.0)
    end

    before { create(:audit_log, organization: organization, tool_event: event, risk_level: "high") }

    it "returns tool-grouped rows with correct aggregates" do
      result = run
      row = tool_row(result, "claude_code")

      expect(row).to be_present
      expect(row[:eventCount]).to eq(1)
      expect(row[:tokensIn]).to eq(1000)
      expect(row[:tokensOut]).to eq(500)
      expect(row[:costUsd]).to be_within(0.001).of(2.0)
    end

    it "orders results by event_count descending" do
      other_event = create(:tool_event, organization: organization, user: user, tool_name: "cursor")
      create(:audit_log, organization: organization, tool_event: other_event, risk_level: "medium")
      create(:tool_event, organization: organization, user: user, tool_name: "claude_code").tap do |e|
        create(:audit_log, organization: organization, tool_event: e, risk_level: "low")
      end

      result = run
      expect(result.first[:toolName]).to eq("claude_code")
    end
  end

  context "when a single event has multiple risky audit_logs" do
    let!(:event) do
      create(:tool_event, organization: organization, user: user,
             tool_name: "claude_code", tokens_in: 500, tokens_out: 200, cost_usd: 1.0)
    end

    before do
      create(:audit_log, organization: organization, tool_event: event, risk_level: "high")
      create(:audit_log, organization: organization, tool_event: event, risk_level: "medium")
    end

    it "counts the event once, not once per audit_log" do
      row = tool_row(run, "claude_code")

      expect(row[:eventCount]).to eq(1)
      expect(row[:tokensIn]).to eq(500)
    end
  end

  context "when events have only none-level audit_logs" do
    before do
      event = create(:tool_event, organization: organization, user: user, tool_name: "cursor")
      create(:audit_log, organization: organization, tool_event: event, risk_level: "none")
    end

    it "reports the tool with zero alerts" do
      expect(tool_row(run, "cursor")).to include(alertCount: 0, totalEvents: 1)
    end
  end

  context "metadata fallback (no audit_log)" do
    it "includes events with a risky metadata risk_level" do
      create(:tool_event, organization: organization, user: user,
             tool_name: "windsurf", tokens_in: 200, tokens_out: 100, cost_usd: 0.5,
             metadata: { "risk_level" => "high" })

      row = tool_row(run, "windsurf")
      expect(row).to be_present
      expect(row[:eventCount]).to eq(1)
    end

    it "counts events with metadata risk_level 'none' as zero alerts" do
      create(:tool_event, organization: organization, user: user,
             tool_name: "aider", metadata: { "risk_level" => "none" })

      expect(tool_row(run, "aider")).to include(alertCount: 0, totalEvents: 1)
    end

    it "counts events with blank metadata risk_level as zero alerts" do
      create(:tool_event, organization: organization, user: user,
             tool_name: "aider", metadata: { "risk_level" => "" })

      expect(tool_row(run, "aider")).to include(alertCount: 0, totalEvents: 1)
    end

    it "ignores the metadata fallback when a none-level audit_log exists" do
      event = create(:tool_event, organization: organization, user: user,
                     tool_name: "cody", metadata: { "risk_level" => "critical" })
      create(:audit_log, organization: organization, tool_event: event, risk_level: "none")

      expect(tool_row(run, "cody")).to include(alertCount: 0, totalEvents: 1)
    end

    it "prefers audit_log: counts event as risky when audit_log is high but metadata is none" do
      event = create(:tool_event, organization: organization, user: user,
                     tool_name: "cody", tokens_in: 100, tokens_out: 50, cost_usd: 0.1,
                     metadata: { "risk_level" => "none" })
      create(:audit_log, organization: organization, tool_event: event, risk_level: "high")

      row = tool_row(run, "cody")
      expect(row[:eventCount]).to eq(1)
      expect(row[:tokensIn]).to eq(100)
      expect(row[:costUsd]).to be_within(0.001).of(0.1)
    end

    it "includes event when it has both a risky and a none-level audit_log" do
      event = create(:tool_event, organization: organization, user: user,
                     tool_name: "windsurf", tokens_in: 300, cost_usd: 0.3)
      create(:audit_log, organization: organization, tool_event: event, risk_level: "critical")
      create(:audit_log, organization: organization, tool_event: event, risk_level: "none")

      row = tool_row(run, "windsurf")
      expect(row[:eventCount]).to eq(1)
    end
  end

  context "org scoping" do
    it "excludes events from other organizations" do
      other_event = create(:tool_event, organization: other_org, user: user, tool_name: "claude_code")
      create(:audit_log, organization: other_org, tool_event: other_event, risk_level: "high")

      expect(run.map { |r| r[:toolName] }).not_to include("claude_code")
    end
  end

  context "time range filtering" do
    let(:now) { Time.current }

    let!(:recent_event) do
      create(:tool_event, organization: organization, user: user,
             tool_name: "claude_code", tokens_in: 100, cost_usd: 0.5,
             occurred_at: now)
    end
    let!(:old_event) do
      create(:tool_event, organization: organization, user: user,
             tool_name: "claude_code", tokens_in: 200, cost_usd: 1.0,
             occurred_at: now - 60.days)
    end

    before do
      create(:audit_log, organization: organization, tool_event: recent_event, risk_level: "high")
      create(:audit_log, organization: organization, tool_event: old_event, risk_level: "high")
    end

    it "returns all events when time_range is nil (all_time)" do
      row = tool_row(run(time_range: nil), "claude_code")
      expect(row[:eventCount]).to eq(2)
    end

    it "restricts to events within the time range" do
      range = { start: now - 7.days, end: now + 1.day }
      row = tool_row(run(time_range: range), "claude_code")

      expect(row[:eventCount]).to eq(1)
      expect(row[:tokensIn]).to eq(100)
    end

    it "includes events at the exact boundary (BETWEEN is inclusive)" do
      range = { start: now - 7.days, end: now }
      row = tool_row(run(time_range: range), "claude_code")

      expect(row[:eventCount]).to eq(1)
    end
  end

  context "project scoping" do
    let!(:project) { create(:project, organization: organization) }

    let!(:proj_event) do
      create(:tool_event, organization: organization, project: project,
             user: user, tool_name: "cursor", cost_usd: 1.0)
    end
    let!(:no_proj_event) do
      create(:tool_event, organization: organization, project: nil,
             user: user, tool_name: "aider", cost_usd: 0.5)
    end

    before do
      create(:audit_log, organization: organization, tool_event: proj_event, risk_level: "high")
      create(:audit_log, organization: organization, tool_event: no_proj_event, risk_level: "high")
    end

    it "scopes by project_id" do
      result = run(project_id: project.id.to_s)
      tool_names = result.map { |r| r[:toolName] }

      expect(tool_names).to include("cursor")
      expect(tool_names).not_to include("aider")
    end

    it "scopes to unassigned events when project_id is 'none'" do
      result = run(project_id: "none")
      tool_names = result.map { |r| r[:toolName] }

      expect(tool_names).to include("aider")
      expect(tool_names).not_to include("cursor")
    end

    it "returns all org events when project_id is nil" do
      result = run(project_id: nil)
      tool_names = result.map { |r| r[:toolName] }

      expect(tool_names).to include("cursor", "aider")
    end
  end

  context "when there are no events at all" do
    it "returns an empty array" do
      expect(run).to eq([])
    end
  end

  context "when a tool has events but no risky ones" do
    it "still returns a zero-alert row so the coverage denominator counts it" do
      create(:tool_event, organization: organization, user: user, tool_name: "claude_code")

      expect(run).to contain_exactly(
        include(toolName: "claude_code", source: "native", alertCount: 0, eventCount: 0, totalEvents: 1, scanned: 0)
      )
    end
  end

  context "with Aixle Flow (partner) events" do
    def flow_event(tool_name)
      create(:tool_event, organization: organization, user: user, tool_name: tool_name, ingest_channel: "partner")
    end

    it "returns a Flow-only tool with zero alerts, unscanned" do
      2.times { flow_event("grok") }

      expect(tool_row(run, "grok")).to include(source: "aixle_flow", alertCount: 0, totalEvents: 2, scanned: 0)
    end

    it "splits a mixed tool into a native row and its own Flow row, leaving the native row unchanged" do
      native = create(:tool_event, organization: organization, user: user, tool_name: "claude_code")
      create(:audit_log, organization: organization, tool_event: native, risk_level: "high")
      3.times { flow_event("claude_code") }

      rows = run.select { |r| r[:toolName] == "claude_code" }
      expect(rows.map { |r| r[:source] }).to contain_exactly("native", "aixle_flow")
      expect(rows.find { |r| r[:source] == "native" }).to include(alertCount: 1, totalEvents: 1)
      expect(rows.find { |r| r[:source] == "aixle_flow" }).to include(alertCount: 0, totalEvents: 3, scanned: 0)
      expect(run.sum { |r| r[:totalEvents] }).to eq(4)
    end
  end
end
