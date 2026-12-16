# frozen_string_literal: true

require "rails_helper"
require "zlib"
require "stringio"

RSpec.describe "Partner::V1::AixleFlowLogs", type: :request do
  let(:organization) { create(:organization) }
  let!(:connector) { create(:organization_connector, :aixle_flow, organization: organization) }
  let(:secret) { connector.plaintext_token }
  let(:member) { create(:user) }

  around do |example|
    original = Rails.cache
    Rails.cache = ActiveSupport::Cache::MemoryStore.new
    example.run
    Rails.cache = original
  end

  before do
    allow(RawEventStore).to receive(:ensure_bucket_exists!)
    allow(RawEventStore).to receive(:store)
    allow(AixleFlow::ContentScanJob).to receive(:perform_async)
    create(:organization_membership, user: member, organization: organization, role: "member")
  end

  def gzip(string)
    io = StringIO.new
    writer = Zlib::GzipWriter.new(io)
    writer.write(string)
    writer.close
    io.string
  end

  def headers(token: secret, encoding: "gzip")
    h = { "Authorization" => "Bearer #{token}", "Content-Type" => "application/json" }
    h["Content-Encoding"] = encoding if encoding
    h
  end

  def post_raw(body, token: secret, encoding: "gzip")
    post "/partner/v1/aixle_flow/logs", params: body, headers: headers(token:, encoding:)
  end

  def post_chunk(chunk, encoding: "gzip", **opts)
    body = chunk.to_json
    body = gzip(body) if encoding == "gzip"
    post_raw(body, encoding: encoding, **opts)
  end

  def chunk(count = 1, resource: {})
    flow_chunk(records: Array.new(count) { flow_record }, resource: resource)
  end

  def stored
    ToolEvent.where(organization_id: organization.id, ingest_channel: "partner")
  end

  def response_json
    JSON.parse(response.body)
  end

  # record_rejection! is gated to one write per minute per connector (fresh cache per example), so each example
  # asserts a single rejection reason.
  def rejection
    connector.reload.rejection_summary
  end

  it "stores a gzip chunk and answers 200 {}" do
    post_chunk(chunk(2))

    expect(response).to have_http_status(:ok)
    expect(response_json).to eq({})
    expect(stored.count).to eq(2)
  end

  it "accepts a plain (non-gzip) body" do
    post_chunk(chunk, encoding: nil)

    expect(response).to have_http_status(:ok)
    expect(stored.count).to eq(1)
  end

  it "does not duplicate when the same chunk is sent again" do
    body = gzip(chunk(2).to_json)
    post_raw(body)
    post_raw(body)

    expect(response).to have_http_status(:ok)
    expect(stored.count).to eq(2)
  end

  it "answers 200 {} and stores nothing for a chunk with zero records" do
    post_chunk(chunk(0))

    expect(response).to have_http_status(:ok)
    expect(response_json).to eq({})
    expect(stored.count).to eq(0)
  end

  it "reports one bad record in partialSuccess as a string count" do
    bad = flow_record("aixle_flow.llm_call.id" => "nope")
    post_chunk(flow_chunk(records: [ flow_record, bad ]))

    expect(response).to have_http_status(:ok)
    expect(response_json["partialSuccess"]["rejectedLogRecords"]).to eq("1")
    expect(response_json["partialSuccess"]["errorMessage"]).to include("record 1")
    expect(stored.count).to eq(1)
  end

  it "shows records refused in partialSuccess on the connector panel" do
    bad = flow_record("aixle_flow.llm_call.id" => "nope")
    post_chunk(flow_chunk(records: [ flow_record, bad ]))

    expect(connector.reload.rejection_summary).to include(
      count: 1, reason: "records_rejected: aixle_flow.llm_call.id is not a UUID"
    )
  end

  describe "raw agent OTLP (FLOW-fix)" do
    def raw_chunk
      raw_claude_code_fixture(email: member.email)
    end

    it "stores the agents' own records and answers 200 {}" do
      post_chunk(raw_chunk)

      expect(response).to have_http_status(:ok)
      expect(response_json).to eq({})
      expect(stored.count).to eq(3)
      expect(stored.pluck(Arel.sql("metadata->>'source_partner'")).uniq).to eq([ "aixle_flow" ])
      expect(stored.where(event_type: "api_request").first.user_id).to eq(member.id)
      expect(connector.reload.rejection_summary).to be_nil
    end

    it "keeps the raw copy of the chunk free of content" do
      kept = nil
      # The chunk copy only; the scan bundle (source aixle_flow_scan) holds the prompt on purpose.
      allow(RawEventStore).to receive(:store) { |json, metadata:, **| kept = json if metadata[:source] == "aixle_flow" }

      post_chunk(raw_chunk)

      expect(kept).to include("aixle_flow.record.id", "claude-sonnet-4-6")
      expect(kept).not_to include("secret plans", "sk-live-123", "cat .env", "shared-login@acme.example")
    end

    it "keeps only Flow's identity of the resource in the raw copy" do
      kept = nil
      allow(RawEventStore).to receive(:store) do |json, metadata:, **|
        kept = JSON.parse(json) if metadata[:source] == "aixle_flow"
      end
      chunk = raw_chunk
      chunk["resourceLogs"].first["resource"]["attributes"] << flow_attr("process.command_args", "claude -p secret plans")

      post_chunk(chunk)

      keys = kept["resourceLogs"].first["resource"]["attributes"].map { |a| a["key"] }
      expect(keys).to include("service.name", "aixle_flow.session.id", "user.email")
      expect(keys).not_to include("process.command_args", "os.type")
    end

    it "refuses a raw record without aixle_flow.record.id in partialSuccess and on the panel" do
      bad = raw_record("user_prompt", "prompt_length" => 1)
      bad["attributes"].reject! { |a| a["key"] == "aixle_flow.record.id" }

      post_chunk(flow_chunk(records: [ raw_record("user_prompt", "prompt_length" => 2), bad ]))

      expect(response_json["partialSuccess"]).to include("rejectedLogRecords" => "1")
      expect(response_json["partialSuccess"]["errorMessage"]).to include("record 1: aixle_flow.record.id missing")
      expect(connector.reload.rejection_summary[:reason]).to eq("records_rejected: aixle_flow.record.id missing")
      expect(stored.count).to eq(1)
    end

    it "answers 200 {} for a format Insights does not parse yet, storing nothing" do
      records = [ raw_record("grok.turn", "prompt" => "hi") ]
      post_chunk(flow_chunk(records:, resource: { "aixle_flow.agent.type" => "grok" }))

      expect(response).to have_http_status(:ok)
      expect(response_json).to eq({})
      expect(stored.count).to eq(0)
    end
  end

  it "attributes a member's email in the same request" do
    post_chunk(chunk(1, resource: { "user.email" => member.email }))

    expect(stored.first.user_id).to eq(member.id)
  end

  it "still answers 200 when raw storage fails" do
    allow(RawEventStore).to receive(:store).and_raise(StandardError, "s3 down")

    post_chunk(chunk)

    expect(response).to have_http_status(:ok)
    expect(stored.count).to eq(1)
  end

  describe "authentication" do
    it "answers 401 without a secret and for a revoked secret" do
      post_raw(gzip(chunk.to_json), token: nil)
      expect(response).to have_http_status(:unauthorized)

      old_secret = secret
      connector.disconnect_aixle_flow!
      post_raw(gzip(chunk.to_json), token: old_secret)
      expect(response).to have_http_status(:unauthorized)
      expect(stored.count).to eq(0)
    end

    it "answers 200 for a rotated secret within its grace window" do
      old_secret = secret
      connector.rotate_aixle_flow_secret!(old_secret)

      post_raw(gzip(chunk.to_json), token: old_secret)

      expect(response).to have_http_status(:ok)
    end
  end

  describe "chunk refusals (422, no quota consumed)" do
    before { OrganizationSetting.set(organization, "ingest_monthly_event_quota", "1") }

    it "refuses a wrong service.name, a missing agent type and a missing session id" do
      [ { "service.name" => "other" }, { "aixle_flow.agent.type" => "" }, { "aixle_flow.session.id" => nil } ].each do |res|
        post_chunk(chunk(1, resource: res))

        expect(response).to have_http_status(:unprocessable_content)
        expect(response_json["error"]).to eq("invalid_request")
      end
    end

    it "refuses two resourceLogs and a missing resourceLogs" do
      two = chunk
      two["resourceLogs"] << two["resourceLogs"].first
      [ two, {} ].each do |body|
        post_chunk(body)

        expect(response).to have_http_status(:unprocessable_content)
      end
    end

    # Too many records is "too big", not "wrong": 413 makes Flow halve the chunk and
    # re-send instead of marking it failed (INSIGHTS_RESEND=true).
    it "answers 413 for more than 1,000 records, storing nothing" do
      post_chunk(chunk(1_001))

      expect(response).to have_http_status(:payload_too_large)
      expect(response_json).to eq("error" => "payload_too_large", "message" => "at most 1000 log records per request")
      expect(stored.count).to eq(0)
    end

    it "refuses bad gzip, bad JSON, a non-object and an empty body" do
      post_raw("not gzip at all")
      expect(response).to have_http_status(:unprocessable_content)
      post_raw(gzip("{nope"))
      expect(response).to have_http_status(:unprocessable_content)
      post_raw(gzip("[1,2]"))
      expect(response).to have_http_status(:unprocessable_content)
      post_raw(gzip(""))
      expect(response).to have_http_status(:unprocessable_content)
      post_raw("", encoding: nil)
      expect(response).to have_http_status(:unprocessable_content)
    end

    it "answers bad gzip and bad JSON with a fixed reason, never a library message" do
      post_raw("not gzip at all")
      expect(response_json["message"]).to eq("body is not valid gzip")

      post_raw(gzip("{nope"))
      expect(response_json["message"]).to eq("body is not valid JSON")
    end

    it "records the rejection on the connector and leaves the quota untouched" do
      post_chunk(chunk(1, resource: { "service.name" => "other" }))
      expect(response).to have_http_status(:unprocessable_content)
      expect(connector.reload.config["rejected_count"].to_i).to be >= 1
      expect(rejection[:count]).to be >= 1
      expect(rejection[:reason]).to eq("chunk_rejected: #{response_json['message']}")

      post_chunk(chunk(1))

      expect(response).to have_http_status(:ok)
    end
  end

  describe "size limits (413)" do
    it "refuses a body over 5 MB" do
      post_raw("x" * (5.megabytes + 1), encoding: nil)

      expect(response).to have_http_status(:content_too_large)
      expect(rejection[:count]).to be >= 1
      expect(rejection[:reason]).to eq("payload_too_large")
    end

    it "refuses a gzip bomb inflating past 50 MB" do
      bomb = gzip("\0" * (51 * 1024 * 1024))
      expect(bomb.bytesize).to be < 5.megabytes

      post_raw(bomb)

      expect(response).to have_http_status(:content_too_large)
      expect(stored.count).to eq(0)
      expect(rejection[:count]).to be >= 1
      expect(rejection[:reason]).to eq("payload_too_large")
    end
  end

  describe "rate limiting" do
    it "answers 429 with Retry-After for the monthly quota, counting records" do
      OrganizationSetting.set(organization, "ingest_monthly_event_quota", "2")

      post_chunk(chunk(2))
      expect(response).to have_http_status(:ok)
      post_chunk(chunk(1))

      expect(response).to have_http_status(:too_many_requests)
      expect(response.headers["Retry-After"].to_i).to be_positive
      expect(rejection[:reason]).to eq("quota_exceeded")
    end

    it "limits a connection to 60 requests per minute" do
      body = gzip(chunk(0).to_json)

      # Frozen inside one minute window: the counter is keyed by the unix minute, so a run that crosses a minute
      # boundary between the 61 requests would otherwise reset it.
      travel_to(Time.current.beginning_of_minute + 10.seconds) do
        60.times { post_raw(body) }
        expect(response).to have_http_status(:ok)

        post_raw(body)

        expect(response).to have_http_status(:too_many_requests)
        expect(response.headers["Retry-After"].to_i).to be_between(1, 60)
        expect(rejection[:count]).to be >= 1
        expect(rejection[:reason]).to eq("rate_limited")
      end
    end

    it "never rejects a 1,000-record chunk on the org per-minute limit" do
      Rails.cache.write("ingest:rate:#{organization.id}:#{Time.current.to_i / 60}", 999)
      OrganizationSetting.set(organization, "ingest_rate_limit_per_minute", "1000")

      post_chunk(chunk(1_000))

      expect(response).to have_http_status(:ok)
    end

    it "fails open when Redis is unavailable" do
      allow(Rails.cache).to receive(:increment).and_return(nil)

      post_chunk(chunk)

      expect(response).to have_http_status(:ok)
    end
  end

  it "answers 5xx, never partialSuccess, when the database write fails" do
    allow(ToolEvents::BatchConnectorUpsert).to receive(:call).and_raise(ActiveRecord::StatementInvalid, "boom")

    expect { post_chunk(chunk) }.to raise_error(ActiveRecord::StatementInvalid)
  end

  describe "Insights temporarily unable to take the chunk (FLOW-fix, INSIGHTS_RESEND)" do
    it "answers 503 with Retry-After when the database is unreachable" do
      allow(ToolEvents::BatchConnectorUpsert).to receive(:call)
        .and_raise(ActiveRecord::ConnectionNotEstablished, "connection to server at 10.0.0.1 failed")

      post_chunk(chunk)

      expect(response).to have_http_status(:service_unavailable)
      expect(response.headers["Retry-After"]).to eq("60")
      expect(response_json).to eq("error" => "temporarily_unavailable", "retry_after" => 60)
      expect(response.body).not_to include("10.0.0.1")
    end

    it "answers 503, not a rejected record, when a record's parser hits a database timeout" do
      allow_any_instance_of(OtelEvents::ClaudeCodeEventBuilder).to receive(:call) # rubocop:disable RSpec/AnyInstance
        .and_raise(ActiveRecord::QueryCanceled, "canceling statement due to statement timeout")

      post_chunk(raw_claude_code_fixture(email: member.email))

      expect(response).to have_http_status(:service_unavailable)
      expect(stored.count).to eq(0)
      expect(connector.reload.rejection_summary).to be_nil
    end
  end
end
