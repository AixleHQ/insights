# frozen_string_literal: true

require "rails_helper"

RSpec.describe Billing::UnmappedActorsQuery do
  let(:organization) { create(:organization) }
  let(:today) { Date.current }

  subject(:actors) { described_class.new(organization: organization, start_date: today - 7, end_date: today).call }

  def null_user_event(metadata:, tool_name: "anthropic_api", cost: 1.0, day: today)
    create(:tool_event,
           organization: organization, user: nil, tool_name: tool_name, event_type: "completion",
           model: "claude-3-5-sonnet", tokens_in: 10, tokens_out: 5, cost_usd: cost,
           metadata: metadata, occurred_at: day.to_time(:utc) + 12.hours)
  end

  it "groups unattributed events by actor identifier with summed cost and event count" do
    null_user_event(metadata: { "identity_arn" => "arn:aws:sts::1:assumed-role/r/jane" }, cost: 2.0)
    null_user_event(metadata: { "identity_arn" => "arn:aws:sts::1:assumed-role/r/jane" }, cost: 3.0)
    null_user_event(metadata: { "identity_arn" => "arn:aws:sts::1:assumed-role/r/bob" }, cost: 1.0)

    jane = actors.find { |a| a[:identifier].end_with?("jane") }
    expect(jane[:event_count]).to eq(2)
    expect(jane[:cost_usd]).to eq(5.0)
    expect(jane[:provider]).to eq("anthropic")
  end

  it "ranks identifiers by cost descending" do
    null_user_event(metadata: { "identity_arn" => "arn/small" }, cost: 1.0)
    null_user_event(metadata: { "identity_arn" => "arn/big" }, cost: 9.0)

    expect(actors.map { |a| a[:identifier] }).to eq(%w[arn/big arn/small])
  end

  it "prefers external_user_id over identity_arn as the identifier" do
    null_user_event(metadata: { "external_user_id" => "ext-1", "identity_arn" => "arn/ignored" }, cost: 4.0)

    expect(actors.map { |a| a[:identifier] }).to eq(%w[ext-1])
  end

  it "surfaces a near-miss candidate_user_id when present" do
    null_user_event(metadata: { "identity_arn" => "arn/near", "candidate_user_id" => "u-123" }, cost: 1.0)

    expect(actors.first[:candidate_user_id]).to eq("u-123")
  end

  it "ignores events without any actor identifier" do
    null_user_event(metadata: {}, cost: 1.0)
    null_user_event(metadata: { "identity_arn" => "" }, cost: 1.0)

    expect(actors).to be_empty
  end

  it "ignores attributed (real-user) events" do
    user = create(:user)
    create(:organization_membership, user: user, organization: organization)
    create(:tool_event, organization: organization, user: user, tool_name: "anthropic_api",
           model: "claude-3-5-sonnet", cost_usd: 5.0, metadata: { "identity_arn" => "arn/attributed" },
           occurred_at: today.to_time(:utc) + 12.hours)

    expect(actors).to be_empty
  end

  it "excludes events outside the window" do
    null_user_event(metadata: { "identity_arn" => "arn/old" }, cost: 1.0, day: today - 30)

    expect(actors).to be_empty
  end

  context "with no start date" do
    it "only scans the hard maximum event window" do
      null_user_event(metadata: { "identity_arn" => "arn/recent" }, day: today - 5)
      null_user_event(metadata: { "identity_arn" => "arn/ancient" }, day: today - 400)

      result = described_class.new(organization: organization, start_date: nil, end_date: nil).call

      expect(result.map { |a| a[:identifier] }).to eq(%w[arn/recent])
    end

    it "anchors the window on the end date" do
      null_user_event(metadata: { "identity_arn" => "arn/old" }, day: today - 400)

      result = described_class.new(organization: organization, start_date: nil, end_date: today - 380).call

      expect(result.map { |a| a[:identifier] }).to eq(%w[arn/old])
    end
  end
end
