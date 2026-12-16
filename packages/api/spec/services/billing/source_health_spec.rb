# frozen_string_literal: true

require "rails_helper"

RSpec.describe Billing::SourceHealth do
  let(:organization) { create(:organization) }
  let(:start_date) { 7.days.ago.to_date }
  let(:end_date) { Date.current }

  def rows
    described_class.new(organization: organization, start_date: start_date, end_date: end_date).call
  end

  def state_of(connector)
    rows.find { |r| r[:connector_id] == connector.id }[:state]
  end

  def event_for(occurred_at)
    create(:tool_event, organization: organization, tool_name: "anthropic_api", occurred_at: occurred_at)
  end

  it "returns an empty list for an organization without connectors" do
    expect(rows).to eq([])
  end

  it "reads key_revoked only for the auth-revoked marker" do
    revoked = create(:organization_connector, :anthropic, organization: organization)
    revoked.mark_error!("HTTP 401", error_kind: "auth_revoked")
    expect(state_of(revoked)).to eq("key_revoked")
  end

  it "reads a generic error as error, not key_revoked" do
    generic = create(:organization_connector, :anthropic, organization: organization)
    generic.mark_error!("HTTP 500 timeout")
    expect(state_of(generic)).to eq("error")
  end

  it "reads a legacy error row (no marker) as error" do
    legacy = create(:organization_connector, :anthropic, organization: organization, status: "error", last_error: "boom")
    expect(state_of(legacy)).to eq("error")
  end

  it "reads testing and never-synced connected rows as data_pending" do
    testing = create(:organization_connector, :anthropic, organization: organization)
    testing.mark_testing!
    expect(state_of(testing)).to eq("data_pending")

    connected = create(:organization_connector, :openrouter, organization: organization, last_sync_at: nil)
    expect(state_of(connected)).to eq("data_pending")
  end

  it "reads a synced connector with no events in range as no_usage_detected, healthy once an event is in range" do
    connector = create(:organization_connector, :anthropic, organization: organization)
    connector.mark_synced!
    expect(state_of(connector)).to eq("no_usage_detected")

    event_for(30.days.ago)
    row = rows.find { |r| r[:connector_id] == connector.id }
    expect(row[:state]).to eq("no_usage_detected")
    expect(row[:last_event_at]).to be_present

    event_for(1.day.ago)
    expect(state_of(connector)).to eq("healthy")
  end

  it "exposes timestamps on a healthy row" do
    connector = create(:organization_connector, :anthropic, organization: organization)
    connector.mark_synced!
    event_for(1.hour.ago)
    row = rows.first
    expect(row).to include(state: "healthy", provider: "anthropic")
    expect(row[:last_sync_at]).to be_present
    expect(row[:last_event_at]).to be_present
  end

  it "excludes disconnected connectors" do
    connector = create(:organization_connector, :anthropic, organization: organization)
    connector.mark_disconnected!
    expect(rows).to eq([])
  end

  it "does not flag event-driven types without a sync schedule as stale" do
    connector = create(:organization_connector, :email_invoice, organization: organization, last_sync_at: 10.days.ago)
    expect(rows.find { |r| r[:connector_id] == connector.id }[:stale]).to be(false)
  end

  it "reads a synced connector of a type without an event mapping as healthy, not no_usage_detected" do
    cursor = create(:organization_connector, :cursor, organization: organization)
    cursor.mark_synced!
    slack = create(:organization_connector, :slack, organization: organization)
    invoice = create(:organization_connector, :email_invoice, organization: organization)
    expect(state_of(cursor)).to eq("healthy")
    expect(state_of(slack)).to eq("healthy")
    expect(state_of(invoice)).to eq("healthy")
    expect(rows.find { |r| r[:connector_id] == cursor.id }[:last_event_at]).to be_nil
  end

  it "derives otel (no sync schedule) from events: pending without events, healthy with events" do
    connector = create(:organization_connector, :otel, organization: organization, last_sync_at: nil)
    expect(state_of(connector)).to eq("data_pending")

    create(:tool_event, organization: organization, tool_name: "claude_code", ingest_channel: "otlp", occurred_at: 1.hour.ago)
    row = rows.find { |r| r[:connector_id] == connector.id }
    expect(row).to include(state: "healthy", stale: false)
    expect(row[:last_event_at]).to be_present
  end

  it "never lists another organization's connectors" do
    create(:organization_connector, :anthropic)
    expect(rows).to eq([])
  end
end
