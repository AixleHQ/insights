# frozen_string_literal: true

require "rails_helper"

RSpec.describe Oauth::OpenaiProvider, type: :service do
  let(:connector) { instance_double("OrganizationConnector", access_token: "sk-admin-test123") }
  let(:provider) { described_class.new(connector) }
  let(:usage_url) { "https://api.openai.com/v1/organization/usage/completions" }

  describe "GET-only constraint" do
    it "does not use any mutating HTTP verb anywhere in the file" do
      source = File.read(Rails.root.join("app/services/oauth/openai_provider.rb"))
      expect(source).not_to match(/Faraday\.(post|put|patch|delete)/)
      expect(source).not_to match(/Net::HTTP::(Post|Put|Patch|Delete)/)
    end

    it "READ_ONLY_CONNECTION is a frozen Faraday connection" do
      connection = described_class.send(:const_get, :READ_ONLY_CONNECTION)
      expect(connection).to be_a(Faraday::Connection)
      expect(connection).to be_frozen
    end
  end

  describe "#test_connection" do
    def stub_test_connection(status:, body: "{}")
      stub_request(:get, usage_url)
        .with(query: hash_including("bucket_width" => "1d"))
        .to_return(status: status, body: body, headers: { "Content-Type" => "application/json" })
    end

    context "when the API key is valid" do
      it "returns success" do
        stub_test_connection(status: 200, body: '{"data":[]}')

        result = provider.test_connection

        expect(result[:success]).to be true
      end
    end

    context "when the key is not an Org Admin key" do
      let(:connector) { instance_double("OrganizationConnector", access_token: "sk-proj-test123") }

      it "returns failure with the admin key hint without calling OpenAI" do
        result = provider.test_connection

        expect(result[:success]).to be false
        expect(result[:error]).to include("Org Admin API key")
        expect(result[:error]).to include("sk-admin-")
        expect(WebMock).not_to have_requested(:get, /organization\/usage\/completions/)
      end
    end

    context "when OpenAI rejects the key (401)" do
      it "surfaces OpenAI's reason instead of the admin key hint" do
        stub_test_connection(
          status: 401,
          body: '{"error":{"message":"Incorrect API key provided: sk-admin-****t123.","type":"invalid_request_error","code":"invalid_api_key"}}'
        )

        result = provider.test_connection

        expect(result[:success]).to be false
        expect(result[:error]).to include("OpenAI rejected the API key (401)")
        expect(result[:error]).to include("Incorrect API key provided")
        expect(result[:error]).not_to include("ensure you are using an Org Admin API key")
      end

      it "never echoes the submitted key back" do
        stub_test_connection(status: 401, body: '{"error":{"message":"Bad key sk-admin-test123"}}')

        result = provider.test_connection

        expect(result[:error]).not_to include("sk-admin-test123")
      end
    end

    context "when OpenAI denies access (403)" do
      it "surfaces OpenAI's reason and points at org/permission problems" do
        stub_test_connection(
          status: 403,
          body: '{"error":{"message":"You have insufficient permissions for this operation. Missing scopes: api.usage.read.","type":"invalid_request_error"}}'
        )

        result = provider.test_connection

        expect(result[:success]).to be false
        expect(result[:error]).to include("(403)")
        expect(result[:error]).to include("Missing scopes: api.usage.read")
        expect(result[:error]).not_to include("ensure you are using an Org Admin API key")
      end

      it "handles a string error body" do
        stub_test_connection(status: 403, body: '{"error":"forbidden"}')

        result = provider.test_connection

        expect(result[:error]).to include("forbidden")
      end
    end

    context "when the error body is not JSON" do
      it "falls back to the status code" do
        stub_test_connection(status: 401, body: "<html>Unauthorized</html>")

        result = provider.test_connection

        expect(result[:success]).to be false
        expect(result[:error]).to include("OpenAI rejected the API key (401)")
      end
    end

    context "when the API returns another error status" do
      it "returns failure with status code in message" do
        stub_test_connection(status: 500)

        result = provider.test_connection

        expect(result[:success]).to be false
        expect(result[:error]).to include("500")
      end
    end

    context "when a network error occurs" do
      it "returns failure with connection error message" do
        stub_request(:get, usage_url)
          .with(query: hash_including("bucket_width" => "1d"))
          .to_raise(Faraday::ConnectionFailed.new("connection refused"))

        result = provider.test_connection

        expect(result[:success]).to be false
        expect(result[:error]).to include("Connection error")
      end
    end
  end

  describe "#fetch_usage" do
    let(:start_date) { Date.new(2026, 4, 8) }
    let(:end_date) { Date.new(2026, 4, 10) }

    let(:single_page_response) do
      {
        "data" => [
          {
            "start_time" => Time.utc(2026, 4, 8).to_i,
            "end_time" => Time.utc(2026, 4, 9).to_i,
            "results" => [
              {
                "model" => "gpt-4o",
                "input_tokens" => 1_000,
                "output_tokens" => 500,
                "input_cached_tokens" => 200,
                "input_audio_tokens" => 0,
                "output_audio_tokens" => 0,
                "num_model_requests" => 3
              }
            ]
          },
          {
            "start_time" => Time.utc(2026, 4, 9).to_i,
            "end_time" => Time.utc(2026, 4, 10).to_i,
            "results" => [
              {
                "model" => "gpt-4o-mini",
                "input_tokens" => 5_000,
                "output_tokens" => 2_000,
                "input_cached_tokens" => 0,
                "input_audio_tokens" => 0,
                "output_audio_tokens" => 0,
                "num_model_requests" => 10
              }
            ]
          }
        ],
        "has_more" => false,
        "next_page" => nil
      }.to_json
    end

    context "when the API returns a single page of results" do
      before do
        stub_request(:get, usage_url)
          .with(query: hash_including("bucket_width" => "1d"))
          .to_return(status: 200, body: single_page_response, headers: { "Content-Type" => "application/json" })
      end

      it "returns one entry per model/day bucket" do
        results = provider.fetch_usage(start_date: start_date, end_date: end_date)
        expect(results.size).to eq(2)
      end

      it "keeps tokens_in cache-exclusive (base input only, AIX-752)" do
        results = provider.fetch_usage(start_date: start_date, end_date: end_date)
        gpt4o = results.find { |r| r[:model] == "gpt-4o" }

        expect(gpt4o[:tokens_in]).to eq(1_000)
      end

      it "reports input_cached_tokens separately as cache_read_tokens (AIX-752)" do
        results = provider.fetch_usage(start_date: start_date, end_date: end_date)
        gpt4o = results.find { |r| r[:model] == "gpt-4o" }
        gpt4o_mini = results.find { |r| r[:model] == "gpt-4o-mini" }

        expect(gpt4o[:cache_read_tokens]).to eq(200)
        expect(gpt4o_mini[:cache_read_tokens]).to eq(0)
      end

      it "never sets cache_write_tokens (OpenAI has no cache-write tier, AIX-752)" do
        results = provider.fetch_usage(start_date: start_date, end_date: end_date)
        gpt4o = results.find { |r| r[:model] == "gpt-4o" }

        expect(gpt4o).not_to have_key(:cache_write_tokens)
      end

      it "maps output_tokens to tokens_out" do
        results = provider.fetch_usage(start_date: start_date, end_date: end_date)
        gpt4o = results.find { |r| r[:model] == "gpt-4o" }

        expect(gpt4o[:tokens_out]).to eq(500)
      end

      it "builds external_id as openai-{model}-{date} when no user/project split" do
        results = provider.fetch_usage(start_date: start_date, end_date: end_date)
        gpt4o = results.find { |r| r[:model] == "gpt-4o" }

        expect(gpt4o[:external_id]).to eq("openai-gpt-4o-2026-04-08")
      end

      it "sets occurred_at from bucket start_time as UTC" do
        results = provider.fetch_usage(start_date: start_date, end_date: end_date)
        gpt4o = results.find { |r| r[:model] == "gpt-4o" }

        expect(gpt4o[:occurred_at]).to be_within(1.second).of(Time.utc(2026, 4, 8))
      end

      it "sends exclusive end_time (end_date + 1 day) and limit=31" do
        provider.fetch_usage(start_date: start_date, end_date: end_date)

        expected_end = (end_date + 1.day).beginning_of_day.utc.to_i.to_s
        expect(WebMock).to have_requested(:get, usage_url)
          .with(query: hash_including("end_time" => expected_end, "limit" => "31"))
      end
    end

    context "when usage rows carry user_id and project_id (AIX-720)" do
      let(:scoped_response) do
        {
          "data" => [
            {
              "start_time" => Time.utc(2026, 4, 8).to_i,
              "results" => [
                { "model" => "gpt-4o", "user_id" => "user_A", "project_id" => "proj_X",
                  "input_tokens" => 100, "output_tokens" => 50, "input_cached_tokens" => 0 },
                { "model" => "gpt-4o", "user_id" => "user_B", "project_id" => "proj_X",
                  "input_tokens" => 200, "output_tokens" => 80, "input_cached_tokens" => 0 }
              ]
            }
          ],
          "has_more" => false,
          "next_page" => nil
        }.to_json
      end

      before do
        stub_request(:get, usage_url)
          .with(query: hash_including("bucket_width" => "1d"))
          .to_return(status: 200, body: scoped_response, headers: { "Content-Type" => "application/json" })
      end

      it "carries the OpenAI user_id and project_id on each entry" do
        results = provider.fetch_usage(start_date: start_date, end_date: end_date)
        a = results.find { |r| r[:openai_user_id] == "user_A" }

        expect(a[:openai_project_id]).to eq("proj_X")
        expect(a[:tokens_in]).to eq(100)
      end

      it "builds a per-user/project external_id so same-day rows do not collide" do
        results = provider.fetch_usage(start_date: start_date, end_date: end_date)
        ids = results.map { |r| r[:external_id] }

        expect(ids).to contain_exactly(
          "openai-proj_X-user_A-gpt-4o-2026-04-08",
          "openai-proj_X-user_B-gpt-4o-2026-04-08"
        )
      end

      it "sends user_id and project_id as group_by dimensions, never the invalid group_by[][] form (AIX-719)" do
        # The old code set "group_by[]" => array, which Faraday serialized to the invalid
        # group_by[][] that OpenAI rejects with HTTP 400. The fix emits indexed keys
        # (group_by[0]=..), verified live against the real API. Here, assert the decoded
        # dimensions are present and the raw query never carries the double-bracket form.
        grouped = stub_request(:get, usage_url)
          .with(query: hash_including("group_by" => %w[model project_id user_id]))
          .to_return(status: 200, body: scoped_response, headers: { "Content-Type" => "application/json" })

        provider.fetch_usage(start_date: start_date, end_date: end_date)

        expect(grouped).to have_been_requested.at_least_once
        expect(WebMock::RequestRegistry.instance.requested_signatures.hash.keys)
          .to all(satisfy { |sig| !sig.uri.to_s.include?("group_by%5B%5D%5B%5D") })
      end
    end

    context "when the API returns multiple pages" do
      let(:page1_response) do
        {
          "data" => [
            {
              "start_time" => Time.utc(2026, 4, 8).to_i,
              "results" => [ { "model" => "gpt-4o", "input_tokens" => 1_000, "output_tokens" => 500, "input_cached_tokens" => 0 } ]
            }
          ],
          "has_more" => true,
          "next_page" => "cursor-abc"
        }.to_json
      end

      let(:page2_response) do
        {
          "data" => [
            {
              "start_time" => Time.utc(2026, 4, 9).to_i,
              "results" => [ { "model" => "gpt-4o", "input_tokens" => 2_000, "output_tokens" => 800, "input_cached_tokens" => 0 } ]
            }
          ],
          "has_more" => false,
          "next_page" => nil
        }.to_json
      end

      before do
        stub_request(:get, usage_url)
          .with(query: hash_excluding("page"))
          .to_return(status: 200, body: page1_response, headers: { "Content-Type" => "application/json" })

        stub_request(:get, usage_url)
          .with(query: hash_including("page" => "cursor-abc"))
          .to_return(status: 200, body: page2_response, headers: { "Content-Type" => "application/json" })
      end

      it "follows next_page cursor and returns all results" do
        results = provider.fetch_usage(start_date: start_date, end_date: end_date)
        expect(results.size).to eq(2)
        expect(WebMock).to have_requested(:get, /organization\/usage\/completions/).twice
      end
    end

    context "when the API returns 403 on page 1" do
      before do
        stub_request(:get, usage_url)
          .with(query: hash_including("bucket_width" => "1d"))
          .to_return(status: 403, body: '{"error":"forbidden"}')
      end

      it "raises PermissionDeniedError" do
        expect { provider.fetch_usage(start_date: start_date, end_date: end_date) }
          .to raise_error(Oauth::PermissionDeniedError)
      end

      it "includes OpenAI's reason in the error" do
        expect { provider.fetch_usage(start_date: start_date, end_date: end_date) }
          .to raise_error(Oauth::PermissionDeniedError, /403.*forbidden/)
      end
    end

    context "when the API returns a non-403 non-success status on page 1" do
      before do
        stub_request(:get, usage_url)
          .with(query: hash_including("bucket_width" => "1d"))
          .to_return(status: 500, body: '{"error":"server_error"}')
      end

      it "returns nil without raising" do
        expect(provider.fetch_usage(start_date: start_date, end_date: end_date)).to be_nil
      end
    end

    context "when the API returns 401 on page 1" do
      before do
        stub_request(:get, usage_url)
          .with(query: hash_including("bucket_width" => "1d"))
          .to_return(status: 401, body: '{"error":"unauthorized"}')
      end

      it "raises ConnectorAuthError (dead key — non-retryable, AIX-858)" do
        expect { provider.fetch_usage(start_date: start_date, end_date: end_date) }
          .to raise_error(Oauth::ConnectorAuthError, /HTTP 401/)
      end
    end

    context "when the API fails mid-pagination (page 2 fails)" do
      let(:page1_response) do
        {
          "data" => [
            {
              "start_time" => Time.utc(2026, 4, 8).to_i,
              "results" => [ { "model" => "gpt-4o", "input_tokens" => 1_000, "output_tokens" => 500, "input_cached_tokens" => 0 } ]
            }
          ],
          "has_more" => true,
          "next_page" => "cursor-abc"
        }.to_json
      end

      before do
        stub_request(:get, usage_url)
          .with(query: hash_excluding("page"))
          .to_return(status: 200, body: page1_response, headers: { "Content-Type" => "application/json" })

        stub_request(:get, usage_url)
          .with(query: hash_including("page" => "cursor-abc"))
          .to_return(status: 500, body: "{}")
      end

      it "returns partial results from successful pages" do
        results = provider.fetch_usage(start_date: start_date, end_date: end_date)
        expect(results.size).to eq(1)
        expect(results.first[:model]).to eq("gpt-4o")
      end
    end

    context "when a bucket has an empty results array" do
      let(:empty_bucket_response) do
        {
          "data" => [ { "start_time" => Time.utc(2026, 4, 8).to_i, "results" => [] } ],
          "has_more" => false,
          "next_page" => nil
        }.to_json
      end

      before do
        stub_request(:get, usage_url)
          .with(query: hash_including("bucket_width" => "1d"))
          .to_return(status: 200, body: empty_bucket_response, headers: { "Content-Type" => "application/json" })
      end

      it "returns an empty array without raising" do
        results = provider.fetch_usage(start_date: start_date, end_date: end_date)
        expect(results).to eq([])
      end
    end

    context "when an entry has a nil model" do
      let(:nil_model_response) do
        {
          "data" => [
            {
              "start_time" => Time.utc(2026, 4, 8).to_i,
              "results" => [
                { "model" => nil, "input_tokens" => 100, "output_tokens" => 50, "input_cached_tokens" => 0 },
                { "model" => "gpt-4o", "input_tokens" => 200, "output_tokens" => 100, "input_cached_tokens" => 0 }
              ]
            }
          ],
          "has_more" => false,
          "next_page" => nil
        }.to_json
      end

      before do
        stub_request(:get, usage_url)
          .with(query: hash_including("bucket_width" => "1d"))
          .to_return(status: 200, body: nil_model_response, headers: { "Content-Type" => "application/json" })
      end

      it "skips the nil-model entry and maps valid ones" do
        results = provider.fetch_usage(start_date: start_date, end_date: end_date)
        expect(results.size).to eq(1)
        expect(results.first[:model]).to eq("gpt-4o")
      end
    end

    context "when a network error occurs on page 1" do
      before do
        stub_request(:get, usage_url)
          .with(query: hash_including("bucket_width" => "1d"))
          .to_raise(Faraday::ConnectionFailed.new("connection refused"))
      end

      it "returns nil without raising" do
        expect(provider.fetch_usage(start_date: start_date, end_date: end_date)).to be_nil
      end
    end

    context "when the API responds 200 with invalid JSON" do
      before do
        stub_request(:get, usage_url)
          .with(query: hash_including("bucket_width" => "1d"))
          .to_return(status: 200, body: "not json", headers: { "Content-Type" => "application/json" })
      end

      it "returns nil without raising" do
        expect(provider.fetch_usage(start_date: start_date, end_date: end_date)).to be_nil
      end
    end

    context "when the API responds 200 with data: null" do
      before do
        stub_request(:get, usage_url)
          .with(query: hash_including("bucket_width" => "1d"))
          .to_return(status: 200, body: '{"data":null,"has_more":false}', headers: { "Content-Type" => "application/json" })
      end

      it "returns an empty array without raising" do
        expect(provider.fetch_usage(start_date: start_date, end_date: end_date)).to eq([])
      end
    end

    context "when MAX_PAGES is reached before has_more becomes false" do
      before do
        stub_const("Oauth::OpenaiProvider::MAX_PAGES", 1)
        stub_request(:get, usage_url)
          .with(query: hash_excluding("page"))
          .to_return(
            status: 200,
            body: {
              "data" => [
                {
                  "start_time" => Time.utc(2026, 4, 8).to_i,
                  "results" => [ { "model" => "gpt-4o", "input_tokens" => 500, "output_tokens" => 200, "input_cached_tokens" => 0 } ]
                }
              ],
              "has_more" => true,
              "next_page" => "cursor-more"
            }.to_json,
            headers: { "Content-Type" => "application/json" }
          )
      end

      it "stops at MAX_PAGES and returns results accumulated so far" do
        results = provider.fetch_usage(start_date: start_date, end_date: end_date)
        expect(results.size).to eq(1)
        expect(WebMock).to have_requested(:get, /completions/).once
      end
    end

    context "when page 2 returns 403" do
      let(:page1_response) do
        {
          "data" => [
            {
              "start_time" => Time.utc(2026, 4, 8).to_i,
              "results" => [ { "model" => "gpt-4o", "input_tokens" => 1_000, "output_tokens" => 500, "input_cached_tokens" => 0 } ]
            }
          ],
          "has_more" => true,
          "next_page" => "cursor-abc"
        }.to_json
      end

      before do
        stub_request(:get, usage_url)
          .with(query: hash_excluding("page"))
          .to_return(status: 200, body: page1_response, headers: { "Content-Type" => "application/json" })

        stub_request(:get, usage_url)
          .with(query: hash_including("page" => "cursor-abc"))
          .to_return(status: 403, body: '{"error":"forbidden"}')
      end

      it "raises PermissionDeniedError even mid-pagination" do
        expect { provider.fetch_usage(start_date: start_date, end_date: end_date) }
          .to raise_error(Oauth::PermissionDeniedError)
      end
    end
  end

  describe "#fetch_costs" do
    let(:costs_url) { "https://api.openai.com/v1/organization/costs" }
    let(:start_date) { Date.new(2026, 4, 8) }
    let(:end_date) { Date.new(2026, 4, 9) }

    def stub_costs(status:, body:)
      stub_request(:get, costs_url)
        .with(query: hash_including("bucket_width" => "1d"))
        .to_return(status: status, body: body.is_a?(Hash) ? body.to_json : body,
                   headers: { "Content-Type" => "application/json" })
    end

    context "when the API returns cost data keyed by model" do
      let(:response_body) do
        {
          "data" => [
            {
              "start_time" => Time.utc(2026, 4, 8).to_i,
              "results" => [
                { "model" => "gpt-4o", "amount" => { "value" => 0.0125, "currency" => "usd" } },
                { "model" => "gpt-4o-mini", "amount" => { "value" => 0.003, "currency" => "usd" } }
              ]
            }
          ],
          "has_more" => false,
          "next_page" => nil
        }
      end

      before { stub_costs(status: 200, body: response_body) }

      it "returns a hash keyed by [model, user, project, date] with the cost value" do
        costs = provider.fetch_costs(start_date: start_date, end_date: end_date)

        expect(costs[[ "gpt-4o", nil, nil, Date.new(2026, 4, 8) ]]).to eq(0.0125)
        expect(costs[[ "gpt-4o-mini", nil, nil, Date.new(2026, 4, 8) ]]).to eq(0.003)
      end
    end

    context "when cost rows are split by user_id and project_id" do
      let(:response_body) do
        {
          "data" => [
            {
              "start_time" => Time.utc(2026, 4, 8).to_i,
              "results" => [
                { "model" => "gpt-4o", "user_id" => "user_A", "project_id" => "proj_X",
                  "amount" => { "value" => 0.01, "currency" => "usd" } },
                { "model" => "gpt-4o", "user_id" => "user_B", "project_id" => "proj_X",
                  "amount" => { "value" => 0.02, "currency" => "usd" } }
              ]
            }
          ],
          "has_more" => false,
          "next_page" => nil
        }
      end

      before { stub_costs(status: 200, body: response_body) }

      it "keeps per-user/project cost cells distinct" do
        costs = provider.fetch_costs(start_date: start_date, end_date: end_date)

        expect(costs[[ "gpt-4o", "user_A", "proj_X", Date.new(2026, 4, 8) ]]).to eq(0.01)
        expect(costs[[ "gpt-4o", "user_B", "proj_X", Date.new(2026, 4, 8) ]]).to eq(0.02)
      end
    end

    context "when the API returns cost data keyed by line_item (model- prefix)" do
      let(:response_body) do
        {
          "data" => [
            {
              "start_time" => Time.utc(2026, 4, 8).to_i,
              "results" => [
                { "line_item" => "model-gpt-4o", "amount" => { "value" => 0.05, "currency" => "usd" } }
              ]
            }
          ],
          "has_more" => false,
          "next_page" => nil
        }
      end

      before { stub_costs(status: 200, body: response_body) }

      it "normalizes line_item by stripping the model- prefix" do
        costs = provider.fetch_costs(start_date: start_date, end_date: end_date)

        expect(costs[[ "gpt-4o", nil, nil, Date.new(2026, 4, 8) ]]).to eq(0.05)
      end
    end

    context "when the API returns per-model sub-line-items (real costs grain)" do
      # The live costs endpoint groups by line_item, splitting one model into
      # "<model>, input" / ", output" / ", cached input" / ", cache writes". They must
      # normalize back to the bare model and sum, so the cost joins the usage model key.
      let(:response_body) do
        {
          "data" => [
            {
              "start_time" => Time.utc(2026, 4, 8).to_i,
              "results" => [
                { "line_item" => "gpt-6-luna, input", "user_id" => "user_A", "project_id" => "proj_X",
                  "amount" => { "value" => 1.2e-06, "currency" => "usd" } },
                { "line_item" => "gpt-6-luna, output", "user_id" => "user_A", "project_id" => "proj_X",
                  "amount" => { "value" => 6.5e-06, "currency" => "usd" } },
                { "line_item" => "gpt-6-luna, cached input", "user_id" => "user_A", "project_id" => "proj_X",
                  "amount" => { "value" => 0.0, "currency" => "usd" } }
              ]
            }
          ],
          "has_more" => false,
          "next_page" => nil
        }
      end

      before { stub_costs(status: 200, body: response_body) }

      it "sums sub-line-items into one bare-model cost cell" do
        costs = provider.fetch_costs(start_date: start_date, end_date: end_date)

        expect(costs[[ "gpt-6-luna", "user_A", "proj_X", Date.new(2026, 4, 8) ]]).to be_within(1e-12).of(7.7e-06)
      end

      it "requests the costs endpoint grouping by line_item (not model), never the invalid group_by[][] form" do
        provider.fetch_costs(start_date: start_date, end_date: end_date)

        expect(
          a_request(:get, costs_url).with(query: hash_including("group_by" => %w[line_item project_id user_id]))
        ).to have_been_made.at_least_once
        expect(WebMock::RequestRegistry.instance.requested_signatures.hash.keys)
          .to all(satisfy { |sig| !sig.uri.to_s.include?("group_by%5B%5D%5B%5D") })
      end
    end

    context "when multiple result rows share the same [model, date]" do
      let(:response_body) do
        {
          "data" => [
            {
              "start_time" => Time.utc(2026, 4, 8).to_i,
              "results" => [
                { "model" => "gpt-4o", "amount" => { "value" => 0.01, "currency" => "usd" } },
                { "model" => "gpt-4o", "amount" => { "value" => 0.02, "currency" => "usd" } }
              ]
            }
          ],
          "has_more" => false,
          "next_page" => nil
        }
      end

      before { stub_costs(status: 200, body: response_body) }

      it "sums the amounts for the same [model, date] key" do
        costs = provider.fetch_costs(start_date: start_date, end_date: end_date)

        expect(costs[[ "gpt-4o", nil, nil, Date.new(2026, 4, 8) ]]).to be_within(0.0001).of(0.03)
      end
    end

    context "when a result has a non-USD currency" do
      let(:response_body) do
        {
          "data" => [
            {
              "start_time" => Time.utc(2026, 4, 8).to_i,
              "results" => [
                { "model" => "gpt-4o", "amount" => { "value" => 5.0, "currency" => "eur" } },
                { "model" => "gpt-4o-mini", "amount" => { "value" => 0.003, "currency" => "usd" } }
              ]
            }
          ],
          "has_more" => false,
          "next_page" => nil
        }
      end

      before { stub_costs(status: 200, body: response_body) }

      it "skips the non-USD row and includes the USD row" do
        costs = provider.fetch_costs(start_date: start_date, end_date: end_date)

        expect(costs.key?([ "gpt-4o", nil, nil, Date.new(2026, 4, 8) ])).to be false
        expect(costs[[ "gpt-4o-mini", nil, nil, Date.new(2026, 4, 8) ]]).to eq(0.003)
      end
    end

    context "when the API returns 403 on page 1" do
      before { stub_costs(status: 403, body: '{"error":"forbidden"}') }

      it "raises PermissionDeniedError" do
        expect { provider.fetch_costs(start_date: start_date, end_date: end_date) }
          .to raise_error(Oauth::PermissionDeniedError)
      end
    end

    context "when page 2 returns 403" do
      let(:page1_body) do
        {
          "data" => [
            {
              "start_time" => Time.utc(2026, 4, 8).to_i,
              "results" => [ { "model" => "gpt-4o", "amount" => { "value" => 0.01, "currency" => "usd" } } ]
            }
          ],
          "has_more" => true,
          "next_page" => "cursor-abc"
        }.to_json
      end

      before do
        stub_request(:get, costs_url)
          .with(query: hash_excluding("page"))
          .to_return(status: 200, body: page1_body, headers: { "Content-Type" => "application/json" })

        stub_request(:get, costs_url)
          .with(query: hash_including("page" => "cursor-abc"))
          .to_return(status: 403, body: '{"error":"forbidden"}')
      end

      it "raises PermissionDeniedError even mid-pagination" do
        expect { provider.fetch_costs(start_date: start_date, end_date: end_date) }
          .to raise_error(Oauth::PermissionDeniedError)
      end
    end

    context "when MAX_PAGES is reached before has_more becomes false" do
      before do
        stub_const("Oauth::OpenaiProvider::MAX_PAGES", 1)
        stub_request(:get, costs_url)
          .with(query: hash_excluding("page"))
          .to_return(
            status: 200,
            body: {
              "data" => [
                {
                  "start_time" => Time.utc(2026, 4, 8).to_i,
                  "results" => [ { "model" => "gpt-4o", "amount" => { "value" => 0.05, "currency" => "usd" } } ]
                }
              ],
              "has_more" => true,
              "next_page" => "cursor-more"
            }.to_json,
            headers: { "Content-Type" => "application/json" }
          )
      end

      it "stops at MAX_PAGES and returns costs accumulated so far" do
        costs = provider.fetch_costs(start_date: start_date, end_date: end_date)

        expect(costs[[ "gpt-4o", nil, nil, Date.new(2026, 4, 8) ]]).to eq(0.05)
        expect(WebMock).to have_requested(:get, /organization\/costs/).once
      end
    end

    context "when the API returns a non-403 non-success status" do
      before { stub_costs(status: 500, body: "{}") }

      it "returns an empty hash without raising" do
        expect(provider.fetch_costs(start_date: start_date, end_date: end_date)).to eq({})
      end
    end

    context "when a network error occurs" do
      before do
        stub_request(:get, costs_url)
          .with(query: hash_including("bucket_width" => "1d"))
          .to_raise(Faraday::ConnectionFailed.new("connection refused"))
      end

      it "returns an empty hash without raising" do
        expect(provider.fetch_costs(start_date: start_date, end_date: end_date)).to eq({})
      end
    end

    context "when the API responds 200 with invalid JSON" do
      before { stub_costs(status: 200, body: "not json") }

      it "returns an empty hash without raising" do
        expect(provider.fetch_costs(start_date: start_date, end_date: end_date)).to eq({})
      end
    end
  end
end
