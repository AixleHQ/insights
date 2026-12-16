# frozen_string_literal: true

require "rails_helper"

RSpec.describe Oauth::CursorProvider do
  let(:organization) { create(:organization) }
  let(:connector) do
    create(:organization_connector, :cursor, organization: organization,
           access_token: "test_cursor_api_key")
  end
  let(:provider) { described_class.new(connector) }

  let(:expected_auth_header) do
    "Basic #{Base64.strict_encode64("test_cursor_api_key:")}"
  end

  describe "#test_connection" do
    it "returns success when /teams/members returns 200" do
      stub_request(:get, "https://api.cursor.com/teams/members")
        .with(headers: { "Authorization" => expected_auth_header })
        .to_return(status: 200, body: '{"teamMembers":[]}', headers: { "Content-Type" => "application/json" })

      result = provider.test_connection
      expect(result).to eq({ success: true })
    end

    it "returns failure with error message on 401" do
      stub_request(:get, "https://api.cursor.com/teams/members")
        .to_return(status: 401, body: '{"error":"unauthorized"}')

      result = provider.test_connection
      expect(result[:success]).to be false
      expect(result[:error]).to match(/Invalid or unauthorised/)
    end

    it "returns failure on 403" do
      stub_request(:get, "https://api.cursor.com/teams/members")
        .to_return(status: 403, body: '{"error":"forbidden"}')

      result = provider.test_connection
      expect(result[:success]).to be false
    end

    it "returns failure on unexpected status" do
      stub_request(:get, "https://api.cursor.com/teams/members")
        .to_return(status: 500, body: "internal error")

      result = provider.test_connection
      expect(result[:success]).to be false
      expect(result[:error]).to include("HTTP 500")
    end

    it "returns failure on connection error" do
      stub_request(:get, "https://api.cursor.com/teams/members")
        .to_raise(Faraday::ConnectionFailed.new("connection refused"))

      result = provider.test_connection
      expect(result[:success]).to be false
      expect(result[:error]).to include("Connection error")
    end
  end

  describe "#fetch_seats" do
    let(:members_response) do
      {
        "teamMembers" => [
          { "name" => "Alice", "email" => "alice@example.com", "isRemoved" => false },
          { "name" => "Bob",   "email" => "bob@example.com",   "isRemoved" => false },
          { "name" => "Carol", "email" => "carol@example.com", "isRemoved" => true }
        ]
      }.to_json
    end

    it "returns count of active members (excludes isRemoved)" do
      stub_request(:get, "https://api.cursor.com/teams/members")
        .to_return(status: 200, body: members_response, headers: { "Content-Type" => "application/json" })

      result = provider.fetch_seats
      expect(result[:seat_count]).to eq(2)
    end

    it "returns 0 when all members are removed" do
      stub_request(:get, "https://api.cursor.com/teams/members")
        .to_return(
          status: 200,
          body: '{"teamMembers":[{"name":"Old","email":"old@x.com","isRemoved":true}]}',
          headers: { "Content-Type" => "application/json" }
        )

      result = provider.fetch_seats
      expect(result[:seat_count]).to eq(0)
    end

    it "raises ConnectorAuthError on 401 (dead key — non-retryable)" do
      stub_request(:get, "https://api.cursor.com/teams/members")
        .to_return(status: 401, body: '{"error":"unauthorized"}')

      expect { provider.fetch_seats }.to raise_error(Oauth::ConnectorAuthError, /HTTP 401/)
    end

    it "raises ConnectorAuthError on 403" do
      stub_request(:get, "https://api.cursor.com/teams/members")
        .to_return(status: 403, body: '{"error":"forbidden"}')

      expect { provider.fetch_seats }.to raise_error(Oauth::ConnectorAuthError, /HTTP 403/)
    end

    it "raises a generic RuntimeError on a non-auth API error (e.g. 500)" do
      stub_request(:get, "https://api.cursor.com/teams/members")
        .to_return(status: 500, body: '{"error":"boom"}')

      expect { provider.fetch_seats }.to raise_error(RuntimeError, /HTTP 500/)
    end
  end

  describe "#fetch_spend" do
    context "with a single page of results" do
      let(:spend_response) do
        {
          "totalPages" => 1,
          "totalMembers" => 2,
          "subscriptionCycleStart" => 1_748_736_000_000,
          "teamMemberSpend" => [
            { "email" => "alice@example.com", "spendCents" => 350.5,  "includedSpendCents" => 2000.0, "fastPremiumRequests" => 150 },
            { "email" => "bob@example.com",   "spendCents" => 125.25, "includedSpendCents" => 1500.0, "fastPremiumRequests" => 80 }
          ]
        }.to_json
      end

      before do
        stub_request(:post, "https://api.cursor.com/teams/spend")
          .with(body: hash_including("page" => 1, "pageSize" => 100))
          .to_return(status: 200, body: spend_response, headers: { "Content-Type" => "application/json" })
      end

      it "sums spendCents as overage_spend_cents" do
        result = provider.fetch_spend
        expect(result[:overage_spend_cents]).to be_within(0.001).of(475.75)
      end

      it "sums includedSpendCents as included_spend_cents (the pool allowance)" do
        result = provider.fetch_spend
        expect(result[:included_spend_cents]).to be_within(0.001).of(3500.0)
      end

      it "derives overall_spend_cents as included + overage (no overallSpendCents in the API)" do
        result = provider.fetch_spend
        expect(result[:overall_spend_cents]).to be_within(0.001).of(3975.75)
      end

      it "sums fastPremiumRequests" do
        result = provider.fetch_spend
        expect(result[:fast_premium_requests]).to eq(230)
      end

      it "converts subscriptionCycleStart epoch ms to ISO8601" do
        result = provider.fetch_spend
        expect(result[:billing_cycle_start]).to match(/\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}Z/)
      end

      it "exposes total_members for cross-check" do
        result = provider.fetch_spend
        expect(result[:total_members]).to eq(2)
      end

      it "preserves fractional cents (does not round)" do
        result = provider.fetch_spend
        expect(result[:overage_spend_cents]).to be_a(Float)
        expect(result[:overage_spend_cents]).not_to eq(result[:overage_spend_cents].round)
      end
    end

    context "with multiple pages" do
      let(:page1) do
        {
          "totalPages" => 2,
          "totalMembers" => 3,
          "subscriptionCycleStart" => 1_748_736_000_000,
          "teamMemberSpend" => [
            { "email" => "a@x.com", "spendCents" => 100.0, "includedSpendCents" => 500.0, "fastPremiumRequests" => 10 }
          ]
        }.to_json
      end

      let(:page2) do
        {
          "totalPages" => 2,
          "totalMembers" => 3,
          "subscriptionCycleStart" => 1_748_736_000_000,
          "teamMemberSpend" => [
            { "email" => "b@x.com", "spendCents" => 200.0, "includedSpendCents" => 800.0, "fastPremiumRequests" => 20 },
            { "email" => "c@x.com", "spendCents" => 50.0,  "includedSpendCents" => 200.0, "fastPremiumRequests" => 5 }
          ]
        }.to_json
      end

      before do
        stub_request(:post, "https://api.cursor.com/teams/spend")
          .with(body: hash_including("page" => 1)).to_return(status: 200, body: page1, headers: { "Content-Type" => "application/json" })
        stub_request(:post, "https://api.cursor.com/teams/spend")
          .with(body: hash_including("page" => 2)).to_return(status: 200, body: page2, headers: { "Content-Type" => "application/json" })
      end

      it "accumulates spend across all pages" do
        result = provider.fetch_spend
        expect(result[:overage_spend_cents]).to be_within(0.001).of(350.0)
        expect(result[:included_spend_cents]).to be_within(0.001).of(1500.0)
        # overall = included (1500) + overage (350)
        expect(result[:overall_spend_cents]).to be_within(0.001).of(1850.0)
        expect(result[:fast_premium_requests]).to eq(35)
      end
    end

    context "when totalPages is 0 or absent (empty/new team)" do
      let(:empty_spend_response) do
        {
          "totalPages" => 0,
          "totalMembers" => 0,
          "subscriptionCycleStart" => 1_748_736_000_000,
          "teamMemberSpend" => []
        }.to_json
      end

      before do
        stub_request(:post, "https://api.cursor.com/teams/spend")
          .with(body: hash_including("page" => 1))
          .to_return(status: 200, body: empty_spend_response, headers: { "Content-Type" => "application/json" })
      end

      it "completes one iteration and returns zero spend without raising" do
        result = provider.fetch_spend
        expect(result[:overage_spend_cents]).to eq(0.0)
        expect(result[:total_members]).to eq(0)
        expect(result[:billing_cycle_start]).to be_present
      end
    end

    it "raises ConnectorAuthError on 403 (dead key — non-retryable)" do
      stub_request(:post, "https://api.cursor.com/teams/spend")
        .to_return(status: 403, body: '{"error":"forbidden"}')

      expect { provider.fetch_spend }.to raise_error(Oauth::ConnectorAuthError, /HTTP 403/)
    end

    it "raises a generic RuntimeError on a non-auth API error (e.g. 500)" do
      stub_request(:post, "https://api.cursor.com/teams/spend")
        .to_return(status: 500, body: '{"error":"boom"}')

      expect { provider.fetch_spend }.to raise_error(RuntimeError, /HTTP 500/)
    end
  end

  describe "#fetch_daily_spend (AIX-844)" do
    let(:url) { "https://api.cursor.com/teams/filtered-usage-events" }
    let(:from) { Time.utc(2026, 10, 10, 2, 29, 36) }
    let(:to) { Time.utc(2026, 11, 3, 21, 19, 35) }

    def events_page(events, has_next:)
      { "usageEvents" => events, "pagination" => { "hasNextPage" => has_next } }.to_json
    end

    it "buckets chargedCents per UTC day, splitting Usage-based overage from included kinds" do
      stub_request(:post, url)
        .with(body: hash_including("startDate" => 1_791_599_376_000, "endDate" => 1_793_740_775_000, "page" => 1))
        .to_return(status: 200, body: events_page([
          { "timestamp" => "1793738481784", "kind" => "Included in Business", "chargedCents" => 28.38453 },
          { "timestamp" => "1793664000000", "kind" => "Usage-based", "chargedCents" => 5.5 },
          { "timestamp" => "1791700000000", "kind" => "Included in Business", "chargedCents" => 10 }
        ], has_next: false))

      expect(provider.fetch_daily_spend(from: from, to: to)).to eq(
        "2026-11-03" => { "included" => 28.38453, "overage" => 5.5 },
        "2026-10-11" => { "included" => 10.0, "overage" => 0.0 }
      )
    end

    it "follows pagination until hasNextPage is false" do
      stub_request(:post, url).with(body: hash_including("page" => 1))
        .to_return(status: 200, body: events_page([ { "timestamp" => "1793738481784", "kind" => "Included in Business", "chargedCents" => 1 } ], has_next: true))
      stub_request(:post, url).with(body: hash_including("page" => 2))
        .to_return(status: 200, body: events_page([ { "timestamp" => "1793738481784", "kind" => "Included in Business", "chargedCents" => 2 } ], has_next: false))

      expect(provider.fetch_daily_spend(from: from, to: to)).to eq("2026-11-03" => { "included" => 3.0, "overage" => 0.0 })
    end

    it "raises on API error" do
      stub_request(:post, url).to_return(status: 500, body: "{}")

      expect { provider.fetch_daily_spend(from: from, to: to) }.to raise_error(RuntimeError, /HTTP 500/)
    end
  end

  describe "#fetch_closed_cycles" do
    let(:events_url) { "https://api.cursor.com/teams/filtered-usage-events" }
    let(:current_cycle_start) { "2026-10-10T02:29:36Z" }
    let(:sep_cycle_ms) { Time.iso8601("2026-09-10T02:29:36Z").to_i * 1000 }
    let(:aug_cycle_ms) { Time.iso8601("2026-08-10T02:29:36Z").to_i * 1000 }

    def events_page(events, has_next: false)
      { "usageEvents" => events, "pagination" => { "hasNextPage" => has_next } }.to_json
    end

    before do
      stub_request(:post, events_url).to_return(status: 200, body: events_page([]))
    end

    it "sums chargedCents per closed cycle, splitting Usage-based into overage and the rest into pool" do
      stub_request(:post, events_url)
        .with(body: hash_including("startDate" => sep_cycle_ms))
        .to_return(status: 200, body: events_page([
          { "kind" => "Included in Business", "chargedCents" => 40.5 },
          { "kind" => "Included in Business", "chargedCents" => 26.5 },
          { "kind" => "Usage-based", "chargedCents" => 12.25 }
        ]))

      cycles = provider.fetch_closed_cycles(current_cycle_start: current_cycle_start, count: 1)

      expect(cycles).to eq([
        {
          "billing_cycle_start"  => "2026-09-10T02:29:36Z",
          "included_spend_cents" => 67.0,
          "overage_spend_cents"  => 12.25,
          "overall_spend_cents"  => 79.25
        }
      ])
    end

    it "queries each cycle up to the millisecond before the next cycle starts" do
      provider.fetch_closed_cycles(current_cycle_start: current_cycle_start, count: 1)

      expect(WebMock).to have_requested(:post, events_url).with(
        body: hash_including(
          "startDate" => sep_cycle_ms,
          "endDate"   => (Time.iso8601(current_cycle_start).to_i * 1000) - 1
        )
      )
    end

    it "walks back the requested number of cycles, newest first" do
      stub_request(:post, events_url)
        .with(body: hash_including("startDate" => aug_cycle_ms))
        .to_return(status: 200, body: events_page([ { "kind" => "Usage-based", "chargedCents" => 5 } ]))
      stub_request(:post, events_url)
        .with(body: hash_including("startDate" => sep_cycle_ms))
        .to_return(status: 200, body: events_page([ { "kind" => "Usage-based", "chargedCents" => 7 } ]))

      cycles = provider.fetch_closed_cycles(current_cycle_start: current_cycle_start, count: 2)

      expect(cycles.map { |c| c["billing_cycle_start"] }).to eq(%w[2026-09-10T02:29:36Z 2026-08-10T02:29:36Z])
    end

    it "skips cycles with no usage events (before the team existed or past vendor retention)" do
      expect(provider.fetch_closed_cycles(current_cycle_start: current_cycle_start, count: 3)).to eq([])
    end

    it "paginates until hasNextPage is false" do
      stub_request(:post, events_url)
        .with(body: hash_including("startDate" => sep_cycle_ms, "page" => 1))
        .to_return(status: 200, body: events_page([ { "kind" => "Usage-based", "chargedCents" => 1 } ], has_next: true))
      stub_request(:post, events_url)
        .with(body: hash_including("startDate" => sep_cycle_ms, "page" => 2))
        .to_return(status: 200, body: events_page([ { "kind" => "Usage-based", "chargedCents" => 2 } ]))

      cycles = provider.fetch_closed_cycles(current_cycle_start: current_cycle_start, count: 1)

      expect(cycles.first["overage_spend_cents"]).to eq(3.0)
    end

    it "fetches a single cycle from ISO8601 strings (the rollover path)" do
      stub_request(:post, events_url)
        .with(body: hash_including("startDate" => sep_cycle_ms))
        .to_return(status: 200, body: events_page([ { "kind" => "Usage-based", "chargedCents" => 4 } ]))

      cycle = provider.fetch_cycle(cycle_start: "2026-09-10T02:29:36Z", cycle_end: current_cycle_start)

      expect(cycle).to include("billing_cycle_start" => "2026-09-10T02:29:36Z", "overage_spend_cents" => 4.0)
    end

    it "raises on API error" do
      stub_request(:post, events_url).to_return(status: 500, body: "boom")

      expect {
        provider.fetch_closed_cycles(current_cycle_start: current_cycle_start, count: 1)
      }.to raise_error(/filtered-usage-events returned HTTP 500/)
    end
  end

  describe "#test_connection and #fetch_seats share one HTTP call" do
    it "only calls /teams/members once when both are invoked on the same instance" do
      stub = stub_request(:get, "https://api.cursor.com/teams/members")
        .to_return(
          status: 200,
          body: '{"teamMembers":[{"name":"Alice","email":"alice@x.com","isRemoved":false}]}',
          headers: { "Content-Type" => "application/json" }
        )

      provider.test_connection
      provider.fetch_seats

      expect(stub).to have_been_requested.once
    end
  end
end
