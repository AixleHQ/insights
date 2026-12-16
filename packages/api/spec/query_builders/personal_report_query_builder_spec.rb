# frozen_string_literal: true

require "rails_helper"

RSpec.describe PersonalReportQueryBuilder do
  let(:user) { create(:user) }

  describe "cache token columns (AIX-752)" do
    before do
      create(:tool_event, user: user, tool_name: "claude_code",
                           tokens_in: 100, tokens_out: 50, cache_read_tokens: 900, cache_write_tokens: 40)
      create(:tool_event, user: user, tool_name: "claude_code",
                           tokens_in: 200, tokens_out: 60, cache_read_tokens: 100, cache_write_tokens: 10)
    end

    it "sums cache_read_tokens and cache_write_tokens for my_token_by_tool" do
      result = described_class.new(user: user, params: { report_type: "my_token_by_tool" }).call
      row = result.rows.first

      expect(row["cache_read_tokens"]).to eq(1_000)
      expect(row["cache_write_tokens"]).to eq(50)
    end

    it "does not add cache columns to my_cost_by_tool (out of scope for this report type)" do
      result = described_class.new(user: user, params: { report_type: "my_cost_by_tool" }).call

      expect(result.columns).not_to include("cache_read_tokens", "cache_write_tokens")
    end
  end
end
