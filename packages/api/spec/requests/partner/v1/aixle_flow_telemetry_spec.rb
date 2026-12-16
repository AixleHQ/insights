# frozen_string_literal: true

require "rails_helper"
require "zlib"
require "stringio"

RSpec.describe "Partner::V1::AixleFlowTelemetry", type: :request do
  let(:organization) { create(:organization) }
  let!(:connector) { create(:organization_connector, :aixle_flow, organization: organization) }
  let(:secret) { connector.plaintext_token }

  around do |example|
    original = Rails.cache
    Rails.cache = ActiveSupport::Cache::MemoryStore.new
    example.run
    Rails.cache = original
  end

  # Traces keep a raw copy since FLOW-358; no S3 in tests.
  before do
    allow(RawEventStore).to receive(:ensure_bucket_exists!)
    allow(RawEventStore).to receive(:store)
  end

  def gzip(string)
    io = StringIO.new
    writer = Zlib::GzipWriter.new(io)
    writer.write(string)
    writer.close
    io.string
  end

  def post_signal(path, body, token: secret, encoding: "gzip")
    headers = { "Authorization" => "Bearer #{token}", "Content-Type" => "application/json" }
    headers["Content-Encoding"] = encoding if encoding
    body = gzip(body) if encoding == "gzip"
    post "/partner/v1/aixle_flow/#{path}", params: body, headers: headers
  end

  def resource(overrides = {})
    { "attributes" => flow_attrs(flow_resource("aixle_flow.agent.service.name" => "claude-code").merge(overrides)) }
  end

  def metrics_body(resource_overrides = {}, entries: 1)
    {
      "resourceMetrics" => Array.new(entries) do
        { "resource" => resource(resource_overrides),
          "scopeMetrics" => [ { "scope" => { "name" => "com.anthropic.claude_code" },
                                "metrics" => [ { "name" => "claude_code.token.usage", "sum" => { "dataPoints" => [] } } ] } ] }
      end
    }.to_json
  end

  def traces_body(resource_overrides = {})
    {
      "resourceSpans" => [
        { "resource" => resource(resource_overrides),
          "scopeSpans" => [ { "scope" => { "name" => "claude_code" },
                              "spans" => [ { "traceId" => "a" * 32, "spanId" => "b" * 16, "name" => "llm_request" } ] } ] }
      ]
    }.to_json
  end

  def response_json
    JSON.parse(response.body)
  end

  { "metrics" => :metrics_body, "traces" => :traces_body }.each do |path, body_method|
    describe "POST /partner/v1/aixle_flow/#{path}" do
      it "answers 200 {} and stores nothing" do
        expect { post_signal(path, send(body_method)) }.not_to change(ToolEvent, :count)

        expect(response).to have_http_status(:ok)
        expect(response_json).to eq({})
      end

      it "accepts a plain body" do
        post_signal(path, send(body_method), encoding: nil)

        expect(response).to have_http_status(:ok)
      end

      it "answers 401 for an unknown secret" do
        post_signal(path, send(body_method), token: "nope")

        expect(response).to have_http_status(:unauthorized)
      end

      it "answers 422 for a resource not named aixle-flow" do
        post_signal(path, send(body_method, { "service.name" => "claude-code" }))

        expect(response).to have_http_status(:unprocessable_content)
        expect(response_json["message"]).to eq("service.name must be aixle-flow")
        expect(connector.reload.rejection_summary[:reason]).to start_with("chunk_rejected:")
      end

      it "answers 422 for a resource without a session" do
        post_signal(path, send(body_method, { "aixle_flow.session.id" => nil }))

        expect(response).to have_http_status(:unprocessable_content)
      end

      it "answers 413 for a body over 5 MB" do
        post_signal(path, "x" * (5.megabytes + 1), encoding: nil)

        expect(response).to have_http_status(:content_too_large)
      end

      it "shares the 60 requests per minute connection limit with logs" do
        body = send(body_method)
        travel_to(Time.current.beginning_of_minute + 10.seconds) do
          Rails.cache.write("partner:logs_rate:#{connector.id}:#{Time.current.to_i / 60}", 60)

          post_signal(path, body)

          expect(response).to have_http_status(:too_many_requests)
          expect(response.headers["Retry-After"].to_i).to be_between(1, 60)
        end
      end

      it "does not consume the organization's monthly record quota" do
        OrganizationSetting.set(organization, "ingest_monthly_event_quota", "1")

        2.times { post_signal(path, send(body_method)) }

        expect(response).to have_http_status(:ok)
        expect(Rails.cache.read("ingest:quota:#{organization.id}:#{Time.current.strftime('%Y-%m')}")).to be_nil
      end
    end
  end

  it "refuses metrics with more than one resource" do
    post_signal("metrics", metrics_body(entries: 2))

    expect(response).to have_http_status(:unprocessable_content)
    expect(response_json["message"]).to eq("exactly one resourceMetrics entry is required")
  end

  describe "raw copy of traces (FLOW-358)" do
    let(:content_span) do
      {
        "traceId" => "a" * 32, "spanId" => "c" * 16, "name" => "chat gpt-5", "kind" => 3,
        "startTimeUnixNano" => flow_nanos(2.minutes.ago), "endTimeUnixNano" => flow_nanos(1.minute.ago),
        "attributes" => flow_attrs(
          "gen_ai.operation.name" => "chat", "gen_ai.request.model" => "gpt-5",
          "gen_ai.usage.input_tokens" => 155, "gen_ai.usage.output_tokens" => 42,
          "gen_ai.input.messages" => "[{\"role\":\"user\",\"content\":\"secret plan\"}]",
          "gen_ai.tool.call.arguments" => "{\"cmd\":\"rm -rf\"}"
        ),
        "events" => [ { "name" => "exception", "timeUnixNano" => "2",
                        "attributes" => flow_attrs("exception.message" => "boom with secret plan") } ],
        "links" => [ { "traceId" => "d" * 32, "spanId" => "e" * 16 } ],
        "status" => { "code" => 2, "message" => "failed: secret plan" }
      }
    end
    let(:copilot_traces) do
      {
        "resourceSpans" => [
          { "resource" => resource("aixle_flow.agent.type" => "copilot_cli",
                                   "aixle_flow.agent.service.name" => "github-copilot"),
            "scopeSpans" => [ { "scope" => { "name" => "github.copilot" }, "spans" => [ content_span ] } ] }
        ]
      }.to_json
    end

    it "keeps a scrubbed raw copy: ids, names, times and usage stay, content goes" do
      stored = nil
      allow(RawEventStore).to receive(:ensure_bucket_exists!)
      allow(RawEventStore).to receive(:store) { |json, **| stored = JSON.parse(json) }

      post_signal("traces", copilot_traces)

      expect(response).to have_http_status(:ok)
      expect(response_json).to eq({})
      span = stored.dig("resourceSpans", 0, "scopeSpans", 0, "spans", 0)
      keys = span["attributes"].map { |a| a["key"] }
      expect(keys).to include("gen_ai.operation.name", "gen_ai.request.model", "gen_ai.usage.input_tokens",
                              "gen_ai.usage.output_tokens")
      expect(keys).not_to include("gen_ai.input.messages", "gen_ai.tool.call.arguments")
      expect(span).to include("traceId" => "a" * 32, "spanId" => "c" * 16, "status" => { "code" => 2 })
      expect(span).not_to have_key("links")
      expect(stored.to_json).not_to include("secret plan", "rm -rf")
    end

    it "answers 200 when the store fails" do
      allow(RawEventStore).to receive(:ensure_bucket_exists!)
      allow(RawEventStore).to receive(:store).and_raise(StandardError, "s3 down")

      post_signal("traces", copilot_traces)

      expect(response).to have_http_status(:ok)
    end

    it "keeps nothing for metrics" do
      allow(RawEventStore).to receive(:store)

      post_signal("metrics", metrics_body)

      expect(RawEventStore).not_to have_received(:store)
    end
  end

  describe "Copilot CLI usage from traces (FLOW-358)" do
    def copilot_body(resource_spans = copilot_resource_spans)
      { "resourceSpans" => [ resource_spans ] }.to_json
    end

    it "stores one usage row per chat span and answers OTLP success" do
      expect { post_signal("traces", copilot_body) }.to change { ToolEvent.where(tool_name: "copilot_cli").count }.by(2)

      expect(response).to have_http_status(:ok)
      expect(response_json).to eq({})
    end

    it "reports a refused span in partialSuccess and on the connection" do
      resource_spans = copilot_resource_spans
      resource_spans["scopeSpans"].first["spans"].find { |s| s["name"] == "chat gpt-5.2" }.delete("spanId")

      post_signal("traces", copilot_body(resource_spans))

      expect(response).to have_http_status(:ok)
      expect(response_json["partialSuccess"]).to eq("rejectedSpans" => "1",
                                                    "errorMessage" => "span 3: traceId or spanId missing")
      expect(connector.reload.rejection_summary).to include(reason: "records_rejected: traceId or spanId missing")
    end

    it "answers 413 over 1,000 spans so Flow halves the request" do
      resource_spans = copilot_resource_spans
      span = resource_spans["scopeSpans"].first["spans"].first
      resource_spans["scopeSpans"].first["spans"] = Array.new(1_001) { |i| span.merge("spanId" => format("%016x", i)) }

      expect { post_signal("traces", copilot_body(resource_spans)) }.not_to change(ToolEvent, :count)

      expect(response).to have_http_status(:payload_too_large)
      expect(response_json).to eq("error" => "payload_too_large", "message" => "at most 1000 spans per request")
    end
  end

  it "refuses a traces request without resourceSpans" do
    post_signal("traces", { "resourceLogs" => [] }.to_json)

    expect(response).to have_http_status(:unprocessable_content)
    expect(response_json["message"]).to eq("resourceSpans missing")
  end
end
