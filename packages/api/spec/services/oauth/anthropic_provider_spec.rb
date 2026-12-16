# frozen_string_literal: true

require 'rails_helper'

RSpec.describe Oauth::AnthropicProvider, type: :service do
  let(:connector) { instance_double('OrganizationConnector', access_token: 'sk-ant-admin01-test123') }
  let(:provider) { described_class.new(connector) }

  describe "GET-only constraint" do
    it "does not use any mutating HTTP verb anywhere in the file" do
      source = File.read(Rails.root.join("app/services/oauth/anthropic_provider.rb"))
      expect(source).not_to match(/Faraday\.(post|put|patch|delete)/)
      expect(source).not_to match(/Net::HTTP::(Post|Put|Patch|Delete)/)
    end

    it "READ_ONLY_CONNECTION is a frozen Faraday connection" do
      connection = described_class.send(:const_get, :READ_ONLY_CONNECTION)
      expect(connection).to be_a(Faraday::Connection)
      expect(connection).to be_frozen
    end
  end

  describe "#fetch_usage" do
    let(:usage_url) { "https://api.anthropic.com/v1/organizations/usage_report/messages" }
    let(:start_date) { Date.new(2026, 4, 8) }
    let(:end_date) { Date.new(2026, 4, 15) }

    let(:single_page_response) do
      {
        "data" => [
          {
            "starting_at" => "2026-04-08T00:00:00Z",
            "ending_at" => "2026-04-09T00:00:00Z",
            "results" => [
              {
                "model" => "claude-sonnet-4-6",
                "uncached_input_tokens" => 50_000,
                "cache_read_input_tokens" => 10_000,
                "cache_creation" => {
                  "ephemeral_1h_input_tokens" => 5_000,
                  "ephemeral_5m_input_tokens" => 2_000
                },
                "output_tokens" => 15_000
              }
            ]
          }
        ],
        "has_more" => false
      }.to_json
    end

    context "when the API returns a single page of results" do
      before do
        stub_request(:get, usage_url)
          .with(query: hash_including("bucket_width" => "1d"))
          .to_return(status: 200, body: single_page_response, headers: { "Content-Type" => "application/json" })
      end

      it "returns one entry per model/day" do
        result = provider.fetch_usage(start_date: start_date, end_date: end_date)

        expect(result.length).to eq(1)
      end

      it "sets the correct external_id" do
        result = provider.fetch_usage(start_date: start_date, end_date: end_date)

        expect(result.first[:external_id]).to eq("anthropic-claude-sonnet-4-6-2026-04-08")
      end

      it "keeps tokens_in cache-exclusive (base input only, AIX-752)" do
        result = provider.fetch_usage(start_date: start_date, end_date: end_date)

        expect(result.first[:tokens_in]).to eq(50_000)
      end

      it "reports cache_read_tokens separately from tokens_in (AIX-752)" do
        result = provider.fetch_usage(start_date: start_date, end_date: end_date)

        expect(result.first[:cache_read_tokens]).to eq(10_000)
      end

      it "reports cache_write_tokens as the sum of cache_creation sub-buckets (AIX-752)" do
        result = provider.fetch_usage(start_date: start_date, end_date: end_date)

        expect(result.first[:cache_write_tokens]).to eq(7_000)
      end

      it "maps output_tokens to tokens_out" do
        result = provider.fetch_usage(start_date: start_date, end_date: end_date)

        expect(result.first[:tokens_out]).to eq(15_000)
      end

      it "parses occurred_at from the bucket starting_at timestamp" do
        result = provider.fetch_usage(start_date: start_date, end_date: end_date)

        expect(result.first[:occurred_at]).to eq(Time.parse("2026-04-08T00:00:00Z"))
      end
    end

    context "when results carry a workspace_id and api_key_id" do
      let(:workspace_response) do
        {
          "data" => [
            {
              "starting_at" => "2026-04-08T00:00:00Z",
              "ending_at" => "2026-04-09T00:00:00Z",
              "results" => [
                {
                  "model" => "claude-sonnet-4-6",
                  "workspace_id" => "wrkspc_abc123",
                  "api_key_id" => "apikey_xyz789",
                  "uncached_input_tokens" => 1_000,
                  "cache_read_input_tokens" => 0,
                  "output_tokens" => 500
                }
              ]
            }
          ],
          "has_more" => false
        }.to_json
      end

      before do
        stub_request(:get, usage_url)
          .with(query: hash_including("bucket_width" => "1d"))
          .to_return(status: 200, body: workspace_response, headers: { "Content-Type" => "application/json" })
      end

      it "groups the request by model, workspace_id and api_key_id" do
        provider.fetch_usage(start_date: start_date, end_date: end_date)

        expect(WebMock).to have_requested(:get, usage_url)
          .with(query: hash_including("group_by" => %w[api_key_id model workspace_id]))
      end

      it "maps workspace_id and api_key_id onto the result and into the external_id" do
        result = provider.fetch_usage(start_date: start_date, end_date: end_date)

        expect(result.first[:workspace_id]).to eq("wrkspc_abc123")
        expect(result.first[:api_key_id]).to eq("apikey_xyz789")
        expect(result.first[:external_id]).to eq("anthropic-wrkspc_abc123-apikey_xyz789-claude-sonnet-4-6-2026-04-08")
      end
    end

    context "when a row has no api_key_id (Workbench / pooled usage)" do
      let(:pooled_response) do
        {
          "data" => [
            {
              "starting_at" => "2026-04-08T00:00:00Z",
              "ending_at" => "2026-04-09T00:00:00Z",
              "results" => [
                {
                  "model" => "claude-sonnet-4-6",
                  "uncached_input_tokens" => 1_000,
                  "cache_read_input_tokens" => 0,
                  "output_tokens" => 500
                }
              ]
            }
          ],
          "has_more" => false
        }.to_json
      end

      before do
        stub_request(:get, usage_url)
          .with(query: hash_including("bucket_width" => "1d"))
          .to_return(status: 200, body: pooled_response, headers: { "Content-Type" => "application/json" })
      end

      it "leaves api_key_id nil and omits it from the external_id" do
        result = provider.fetch_usage(start_date: start_date, end_date: end_date)

        expect(result.first[:api_key_id]).to be_nil
        expect(result.first[:external_id]).to eq("anthropic-claude-sonnet-4-6-2026-04-08")
      end
    end

    context "when the API returns multiple pages" do
      let(:page1_response) do
        {
          "data" => [
            {
              "starting_at" => "2026-04-08T00:00:00Z",
              "ending_at" => "2026-04-09T00:00:00Z",
              "results" => [ { "model" => "claude-sonnet-4-6", "uncached_input_tokens" => 1_000, "cache_read_input_tokens" => 0, "output_tokens" => 500 } ]
            }
          ],
          "has_more" => true,
          "next_page" => "cursor_abc"
        }.to_json
      end

      let(:page2_response) do
        {
          "data" => [
            {
              "starting_at" => "2026-04-09T00:00:00Z",
              "ending_at" => "2026-04-10T00:00:00Z",
              "results" => [ { "model" => "claude-3-5-haiku", "uncached_input_tokens" => 2_000, "cache_read_input_tokens" => 0, "output_tokens" => 800 } ]
            }
          ],
          "has_more" => false
        }.to_json
      end

      before do
        stub_request(:get, usage_url)
          .with(query: hash_excluding("page"))
          .to_return(status: 200, body: page1_response, headers: { "Content-Type" => "application/json" })

        stub_request(:get, usage_url)
          .with(query: hash_including("page" => "cursor_abc"))
          .to_return(status: 200, body: page2_response, headers: { "Content-Type" => "application/json" })
      end

      it "fetches all pages and merges results" do
        result = provider.fetch_usage(start_date: start_date, end_date: end_date)

        expect(result.length).to eq(2)
        expect(result.map { |r| r[:model] }).to contain_exactly("claude-sonnet-4-6", "claude-3-5-haiku")
      end
    end

    context "when cache_creation contains non-token keys" do
      let(:response_with_extra_keys) do
        {
          "data" => [
            {
              "starting_at" => "2026-04-08T00:00:00Z",
              "ending_at" => "2026-04-09T00:00:00Z",
              "results" => [
                {
                  "model" => "claude-sonnet-4-6",
                  "uncached_input_tokens" => 10_000,
                  "cache_read_input_tokens" => 0,
                  "cache_creation" => {
                    "ephemeral_1h_input_tokens" => 5_000,
                    "some_future_non_token_key" => "not_a_number"
                  },
                  "output_tokens" => 5_000
                }
              ]
            }
          ],
          "has_more" => false
        }.to_json
      end

      before do
        stub_request(:get, usage_url)
          .with(query: hash_including("bucket_width" => "1d"))
          .to_return(status: 200, body: response_with_extra_keys, headers: { "Content-Type" => "application/json" })
      end

      it "only sums cache_creation keys ending in _tokens into cache_write_tokens" do
        result = provider.fetch_usage(start_date: start_date, end_date: end_date)

        expect(result.first[:cache_write_tokens]).to eq(5_000)
        expect(result.first[:tokens_in]).to eq(10_000)
      end
    end

    context "when the API returns a non-success status on page 1" do
      it "raises ConnectorAuthError on 401 (dead key — non-retryable, AIX-858)" do
        stub_request(:get, usage_url)
          .with(query: hash_including("bucket_width" => "1d"))
          .to_return(status: 401, body: '{"error":"unauthorized"}')

        expect {
          provider.fetch_usage(start_date: start_date, end_date: end_date)
        }.to raise_error(Oauth::ConnectorAuthError, /HTTP 401/)
      end

      it "raises ConnectorAuthError on 403" do
        stub_request(:get, usage_url)
          .with(query: hash_including("bucket_width" => "1d"))
          .to_return(status: 403, body: '{"error":"forbidden"}')

        expect {
          provider.fetch_usage(start_date: start_date, end_date: end_date)
        }.to raise_error(Oauth::ConnectorAuthError, /HTTP 403/)
      end

      it "returns nil on a non-auth failure (e.g. 500)" do
        stub_request(:get, usage_url)
          .with(query: hash_including("bucket_width" => "1d"))
          .to_return(status: 500, body: '{"error":"server error"}')

        expect(provider.fetch_usage(start_date: start_date, end_date: end_date)).to be_nil
      end
    end

    context "when the API fails mid-pagination (page 2 fails)" do
      let(:page1_response) do
        {
          "data" => [
            {
              "starting_at" => "2026-04-08T00:00:00Z",
              "ending_at" => "2026-04-09T00:00:00Z",
              "results" => [ { "model" => "claude-sonnet-4-6", "uncached_input_tokens" => 1_000, "cache_read_input_tokens" => 0, "output_tokens" => 500 } ]
            }
          ],
          "has_more" => true,
          "next_page" => "cursor_abc"
        }.to_json
      end

      before do
        stub_request(:get, usage_url)
          .with(query: hash_excluding("page"))
          .to_return(status: 200, body: page1_response, headers: { "Content-Type" => "application/json" })

        stub_request(:get, usage_url)
          .with(query: hash_including("page" => "cursor_abc"))
          .to_return(status: 500, body: '{"error":"server error"}')
      end

      it "returns partial results from successful pages" do
        result = provider.fetch_usage(start_date: start_date, end_date: end_date)

        expect(result.length).to eq(1)
        expect(result.first[:model]).to eq("claude-sonnet-4-6")
      end
    end

    context "when a network error occurs" do
      before do
        stub_request(:get, usage_url)
          .with(query: hash_including("bucket_width" => "1d"))
          .to_raise(Faraday::ConnectionFailed.new("connection refused"))
      end

      it "returns nil" do
        result = provider.fetch_usage(start_date: start_date, end_date: end_date)

        expect(result).to be_nil
      end
    end
  end

  describe "#fetch_seat_summary" do
    let(:summaries_url) { "https://api.anthropic.com/v1/organizations/analytics/summaries" }
    let(:users_url) { "https://api.anthropic.com/v1/organizations/users" }

    it "returns the seat counts from a flat summary payload" do
      stub_request(:get, summaries_url).to_return(
        status: 200,
        body: { "assigned_seat_count" => 12, "pending_invite_count" => 2,
                "monthly_active_user_count" => 9 }.to_json,
        headers: { "Content-Type" => "application/json" }
      )

      result = provider.fetch_seat_summary

      expect(result).to eq(assigned_seat_count: 12, pending_invite_count: 2, monthly_active_user_count: 9)
    end

    it "prefers the analytics path and does not call the /users fallback when it succeeds" do
      stub_request(:get, summaries_url).to_return(
        status: 200,
        body: { "assigned_seat_count" => 12 }.to_json,
        headers: { "Content-Type" => "application/json" }
      )

      provider.fetch_seat_summary

      expect(WebMock).not_to have_requested(:get, users_url)
    end

    it "unwraps a data-wrapped summary payload" do
      stub_request(:get, summaries_url).to_return(
        status: 200,
        body: { "data" => { "assigned_seat_count" => 7, "monthly_active_user_count" => 5 } }.to_json,
        headers: { "Content-Type" => "application/json" }
      )

      expect(provider.fetch_seat_summary).to include(assigned_seat_count: 7, monthly_active_user_count: 5)
    end

    context "when analytics/summaries is forbidden (missing read:analytics scope)" do
      before do
        stub_request(:get, summaries_url).to_return(
          status: 403,
          body: '{"type":"error","error":{"type":"permission_error","message":"Missing required scopes."}}'
        )
      end

      it "falls back to counting org members via /organizations/users" do
        stub_request(:get, users_url)
          .with(query: hash_including("limit" => "1000"))
          .to_return(status: 200,
                     body: { "data" => [ { "role" => "admin" }, { "role" => "user" } ], "has_more" => false }.to_json,
                     headers: { "Content-Type" => "application/json" })

        expect(provider.fetch_seat_summary).to eq(
          assigned_seat_count: 2, pending_invite_count: nil, monthly_active_user_count: nil
        )
      end

      it "paginates the /users fallback and sums members across pages" do
        stub_request(:get, users_url)
          .with(query: hash_excluding("page"))
          .to_return(status: 200,
                     body: { "data" => [ { "role" => "admin" }, { "role" => "user" } ],
                             "has_more" => true, "next_page" => "cursor_u2" }.to_json,
                     headers: { "Content-Type" => "application/json" })
        stub_request(:get, users_url)
          .with(query: hash_including("page" => "cursor_u2"))
          .to_return(status: 200,
                     body: { "data" => [ { "role" => "user" } ], "has_more" => false }.to_json,
                     headers: { "Content-Type" => "application/json" })

        expect(provider.fetch_seat_summary).to include(assigned_seat_count: 3)
      end

      it "returns nil when the /users fallback also fails (job skips cleanly)" do
        stub_request(:get, users_url)
          .with(query: hash_including("limit" => "1000"))
          .to_return(status: 403, body: '{"error":"forbidden"}')

        expect(provider.fetch_seat_summary).to be_nil
      end

      it "returns nil when the /users fallback raises a network error" do
        stub_request(:get, users_url)
          .with(query: hash_including("limit" => "1000"))
          .to_raise(Faraday::ConnectionFailed.new("refused"))

        expect(provider.fetch_seat_summary).to be_nil
      end
    end

    it "falls back to /users when analytics succeeds but carries no assigned_seat_count" do
      stub_request(:get, summaries_url).to_return(
        status: 200, body: { "monthly_active_user_count" => 5 }.to_json,
        headers: { "Content-Type" => "application/json" }
      )
      stub_request(:get, users_url)
        .with(query: hash_including("limit" => "1000"))
        .to_return(status: 200, body: { "data" => [ { "role" => "user" } ], "has_more" => false }.to_json,
                   headers: { "Content-Type" => "application/json" })

      expect(provider.fetch_seat_summary).to eq(
        assigned_seat_count: 1, pending_invite_count: nil, monthly_active_user_count: nil
      )
    end

    it "returns nil on a network error against analytics/summaries" do
      stub_request(:get, summaries_url).to_raise(Faraday::ConnectionFailed.new("refused"))

      expect(provider.fetch_seat_summary).to be_nil
    end
  end

  describe '#test_connection' do
    let(:usage_url) { 'https://api.anthropic.com/v1/organizations/usage_report/messages' }

    def stub_test_connection(status:, body: '{}')
      stub_request(:get, usage_url)
        .with(query: hash_including('bucket_width' => '1d'))
        .to_return(status: status, body: body, headers: { 'Content-Type' => 'application/json' })
    end

    context 'when the API key is not an Admin key (wrong prefix)' do
      let(:connector) { instance_double('OrganizationConnector', access_token: 'sk-ant-api03-EXAMPLE-workspace-key') }

      it 'returns failure without making an API call' do
        result = provider.test_connection

        expect(result[:success]).to be false
        expect(result[:error]).to include('Admin API key')
        expect(WebMock).not_to have_requested(:get, usage_url)
      end
    end

    context 'when the API key is blank' do
      let(:connector) { instance_double('OrganizationConnector', access_token: nil) }

      it 'returns failure without making an API call' do
        result = provider.test_connection

        expect(result[:success]).to be false
        expect(result[:error]).to include('Admin API key')
        expect(WebMock).not_to have_requested(:get, usage_url)
      end
    end

    context 'when the admin API key is valid' do
      it 'returns success' do
        stub_test_connection(status: 200, body: '{"data":[],"has_more":false}')

        result = provider.test_connection

        expect(result[:success]).to be true
      end
    end

    context 'when the API key is invalid (401)' do
      it 'returns failure with admin key guidance' do
        stub_test_connection(status: 401, body: '{"error":"unauthorized"}')

        result = provider.test_connection

        expect(result[:success]).to be false
        expect(result[:error]).to include('Admin API key')
      end
    end

    context 'when the API key is forbidden (403)' do
      it 'returns failure with admin key guidance' do
        stub_test_connection(status: 403, body: '{"error":"forbidden"}')

        result = provider.test_connection

        expect(result[:success]).to be false
        expect(result[:error]).to include('Admin API key')
      end
    end

    context 'when the API returns another error status' do
      it 'returns failure with status code in message' do
        stub_test_connection(status: 500)

        result = provider.test_connection

        expect(result[:success]).to be false
        expect(result[:error]).to include('500')
      end
    end

    context 'when a network error occurs' do
      it 'returns failure with connection error message' do
        stub_request(:get, usage_url)
          .with(query: hash_including('bucket_width' => '1d'))
          .to_raise(Faraday::ConnectionFailed.new('connection refused'))

        result = provider.test_connection

        expect(result[:success]).to be false
        expect(result[:error]).to include('Connection error')
      end
    end
  end

  describe "#api_key_email_map (AIX-828)" do
    let(:api_keys_url) { "https://api.anthropic.com/v1/organizations/api_keys" }
    let(:users_url) { "https://api.anthropic.com/v1/organizations/users" }

    it "maps api_key_id to the owner's email via created_by -> users" do
      stub_request(:get, api_keys_url).with(query: hash_including({ "limit" => "100" })).to_return(
        status: 200,
        body: {
          data: [
            { id: "apikey_personal", name: "Dev key", created_by: { id: "user_1", type: "user" } },
            { id: "apikey_service", name: "CI key", created_by: nil }
          ],
          has_more: false
        }.to_json
      )
      stub_request(:get, users_url).with(query: hash_including({ "limit" => "1000" })).to_return(
        status: 200,
        body: { data: [ { id: "user_1", email: "dev@example.com" } ], has_more: false }.to_json
      )

      expect(provider.api_key_email_map).to eq({ "apikey_personal" => "dev@example.com" })
    end

    it "returns an empty map when the api_keys endpoint lacks the scope (403)" do
      stub_request(:get, api_keys_url).with(query: hash_including({ "limit" => "100" }))
        .to_return(status: 403, body: '{"error":"forbidden"}')

      expect(provider.api_key_email_map).to eq({})
      # Never hits /users once the owners lookup fails.
      expect(WebMock).not_to have_requested(:get, users_url)
    end

    it "skips keys whose created_by has no matching user email" do
      stub_request(:get, api_keys_url).with(query: hash_including({ "limit" => "100" })).to_return(
        status: 200,
        body: { data: [ { id: "apikey_orphan", created_by: { id: "user_missing" } } ], has_more: false }.to_json
      )
      stub_request(:get, users_url).with(query: hash_including({ "limit" => "1000" })).to_return(
        status: 200,
        body: { data: [ { id: "user_1", email: "dev@example.com" } ], has_more: false }.to_json
      )

      expect(provider.api_key_email_map).to eq({})
    end

    it "paginates /api_keys via after_id/last_id" do
      stub_request(:get, api_keys_url).with(query: hash_including({ "limit" => "100" })).to_return(
        status: 200,
        body: {
          data: [ { id: "apikey_a", created_by: { id: "user_1" } } ],
          has_more: true, last_id: "apikey_a"
        }.to_json
      )
      stub_request(:get, api_keys_url).with(query: hash_including({ "after_id" => "apikey_a" })).to_return(
        status: 200,
        body: {
          data: [ { id: "apikey_b", created_by: { id: "user_2" } } ],
          has_more: false
        }.to_json
      )
      stub_request(:get, users_url).with(query: hash_including({ "limit" => "1000" })).to_return(
        status: 200,
        body: {
          data: [ { id: "user_1", email: "a@example.com" }, { id: "user_2", email: "b@example.com" } ],
          has_more: false
        }.to_json
      )

      expect(provider.api_key_email_map).to eq(
        { "apikey_a" => "a@example.com", "apikey_b" => "b@example.com" }
      )
    end
  end
end
