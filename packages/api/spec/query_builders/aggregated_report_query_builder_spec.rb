# frozen_string_literal: true

require "rails_helper"

RSpec.describe AggregatedReportQueryBuilder do
  let(:organization) { create(:organization) }
  let(:user) { create(:user) }

  describe "cache token columns (AIX-752)" do
    before do
      create(:tool_event, organization: organization, user: user, tool_name: "claude_code",
                           tokens_in: 100, tokens_out: 50, cache_read_tokens: 900, cache_write_tokens: 40)
      create(:tool_event, organization: organization, user: user, tool_name: "claude_code",
                           tokens_in: 200, tokens_out: 60, cache_read_tokens: 100, cache_write_tokens: 10)
    end

    it "sums cache_read_tokens and cache_write_tokens for token_by_tool" do
      result = described_class.new(organization: organization, params: { report_type: "token_by_tool" }).call
      row = result.rows.first

      expect(row["cache_read_tokens"]).to eq(1_000)
      expect(row["cache_write_tokens"]).to eq(50)
    end

    it "sums cache_read_tokens and cache_write_tokens for token_by_user" do
      result = described_class.new(organization: organization, params: { report_type: "token_by_user" }).call
      row = result.rows.first

      expect(row["cache_read_tokens"]).to eq(1_000)
      expect(row["cache_write_tokens"]).to eq(50)
    end

    it "does not add cache columns to cost_by_tool (out of scope for this report type)" do
      result = described_class.new(organization: organization, params: { report_type: "cost_by_tool" }).call

      expect(result.columns).not_to include("cache_read_tokens", "cache_write_tokens")
    end
  end
end
