# frozen_string_literal: true

require "rails_helper"
require Rails.root.join("db/migrate/20260831140000_backfill_cache_tokens_from_metadata.rb")

RSpec.describe BackfillCacheTokensFromMetadata, type: :migration do
  subject(:migration) { described_class.new }

  let(:organization) { create(:organization) }
  let(:user) { create(:user) }

  it "populates cache_read_tokens/cache_write_tokens from metadata for legacy rows" do
    event = create(:tool_event, organization: organization, user: user,
                                 cache_read_tokens: 0, cache_write_tokens: 0,
                                 metadata: { "cache_read_tokens" => "12650378", "cache_write_tokens" => "29413" })

    migration.up
    event.reload

    expect(event.cache_read_tokens).to eq(12_650_378)
    expect(event.cache_write_tokens).to eq(29_413)
  end

  it "leaves metadata untouched (additive, unlike AIX-350/519)" do
    event = create(:tool_event, organization: organization, user: user,
                                 cache_read_tokens: 0, cache_write_tokens: 0,
                                 metadata: { "cache_read_tokens" => "500", "session_id" => "abc" })

    migration.up
    event.reload

    expect(event.metadata["cache_read_tokens"]).to eq("500")
    expect(event.metadata["session_id"]).to eq("abc")
  end

  it "does not touch rows whose columns are already non-zero" do
    event = create(:tool_event, organization: organization, user: user,
                                 cache_read_tokens: 111, cache_write_tokens: 222,
                                 metadata: { "cache_read_tokens" => "999", "cache_write_tokens" => "999" })

    migration.up
    event.reload

    expect(event.cache_read_tokens).to eq(111)
    expect(event.cache_write_tokens).to eq(222)
  end

  it "ignores malformed (non-integer) metadata values" do
    event = create(:tool_event, organization: organization, user: user,
                                 cache_read_tokens: 0, cache_write_tokens: 0,
                                 metadata: { "cache_read_tokens" => "not_a_number" })

    migration.up
    event.reload

    expect(event.cache_read_tokens).to eq(0)
  end

  it "is a no-op for rows with no cache metadata at all" do
    event = create(:tool_event, organization: organization, user: user,
                                 cache_read_tokens: 0, cache_write_tokens: 0,
                                 metadata: { "session_id" => "no-cache-data" })

    expect { migration.up }.not_to raise_error
    event.reload

    expect(event.cache_read_tokens).to eq(0)
    expect(event.cache_write_tokens).to eq(0)
  end

  describe "#down" do
    it "re-zeroes columns whose metadata still carries a matching value" do
      event = create(:tool_event, organization: organization, user: user,
                                   cache_read_tokens: 500, cache_write_tokens: 200,
                                   metadata: { "cache_read_tokens" => "500", "cache_write_tokens" => "200" })

      migration.down
      event.reload

      expect(event.cache_read_tokens).to eq(0)
      expect(event.cache_write_tokens).to eq(0)
    end

    it "leaves rows without matching metadata keys untouched" do
      event = create(:tool_event, organization: organization, user: user,
                                   cache_read_tokens: 500, cache_write_tokens: 200,
                                   metadata: { "session_id" => "no-cache-metadata" })

      migration.down
      event.reload

      expect(event.cache_read_tokens).to eq(500)
      expect(event.cache_write_tokens).to eq(200)
    end
  end
end
