# frozen_string_literal: true

# Builds OTLP/HTTP JSON ResourceLogs chunks the way Aixle Flow sends them.
module AixleFlowChunks
  CALL_IDS = %w[
    11111111-1111-4111-8111-111111111111
    22222222-2222-4222-8222-222222222222
    33333333-3333-4333-8333-333333333333
  ].freeze

  def flow_attr(key, value)
    wrapped = case value
    when true, false then { "boolValue" => value }
    when Integer then { "intValue" => value.to_s } # proto JSON int64 is a string
    when Float then { "doubleValue" => value }
    else { "stringValue" => value.to_s }
    end
    { "key" => key, "value" => wrapped }
  end

  def flow_attrs(hash)
    hash.compact.map { |key, value| flow_attr(key, value) }
  end

  def flow_nanos(time = Time.current)
    (time.to_r * 1_000_000_000).to_i.to_s
  end

  def flow_resource(overrides = {})
    {
      "service.name" => "aixle-flow",
      "aixle_flow.agent.type" => "claude_code",
      "aixle_flow.session.id" => "sess-1",
      "aixle_flow.session.type" => "workflow",
      "aixle_flow.workflow_run.id" => "wr-1",
      "aixle_flow.company.id" => "company-1",
      "aixle_flow.project.id" => "flow-proj-1",
      "aixle_flow.project.name" => "Flow Project"
    }.merge(overrides)
  end

  # String-key overrides arrive as keywords when passed without braces, so they are
  # collected in **extra and merged with an explicit overrides hash.
  def flow_record(overrides = {}, at: Time.current, **extra)
    attrs = {
      "event.name" => "aixle_flow.llm_call",
      "aixle_flow.llm_call.id" => SecureRandom.uuid,
      "gen_ai.request.model" => "claude-sonnet-4-6",
      "gen_ai.provider.name" => "anthropic",
      "aixle_flow.usage.input_tokens" => 1000,
      "aixle_flow.usage.output_tokens" => 500,
      "aixle_flow.cost.usd" => 0.0123,
      "aixle_flow.cost.basis" => "reported",
      "aixle_flow.duration_ms" => 1200
    }.merge(overrides).merge(extra)
    { "timeUnixNano" => flow_nanos(at), "attributes" => flow_attrs(attrs) }
  end

  # nil values drop the attribute (omitted, not zero).
  def flow_chunk(records:, resource: {})
    {
      "resourceLogs" => [
        { "resource" => { "attributes" => flow_attrs(flow_resource(resource)) },
          "scopeLogs" => [ { "scope" => { "name" => "aixle-flow" }, "logRecords" => records } ] }
      ]
    }
  end

  def flow_resource_log(records:, resource: {})
    flow_chunk(records:, resource:)["resourceLogs"].first
  end

  # One of the agents' own records as Flow relays it (raw OTLP): the agent's attributes
  # plus Flow's aixle_flow.record.id.
  def raw_record(event_name, attrs = {}, at: Time.current, record_id: SecureRandom.hex(16), **extra)
    all = { "event.name" => event_name, "aixle_flow.record.id" => record_id }.merge(attrs).merge(extra)
    { "timeUnixNano" => flow_nanos(at), "attributes" => flow_attrs(all) }
  end

  # A raw chunk: Flow's resource with the agent's own service.name moved aside.
  def raw_resource_log(records:, resource: {})
    flow_resource_log(records:, resource: { "aixle_flow.agent.service.name" => "claude-code" }.merge(resource))
  end

  # A Claude Code chunk as Flow relays it: api_request (usage), user_prompt, tool_result
  # and a raw API body record, every record carrying content and the shared login's
  # record-level user.email.
  def raw_claude_code_fixture(email: nil, project_id: nil)
    json = Rails.root.join("spec/fixtures/aixle_flow/raw_claude_code_chunk.json").read
    fill_raw_fixture(JSON.parse(json), email:, project_id:)
  end

  # Codex's own OTLP (spec/fixtures/otel) with Flow's resource and record ids.
  def raw_codex_fixture(email: nil)
    chunk = JSON.parse(Rails.root.join("spec/fixtures/otel/codex-otlp-logs.json").read)
    resource_log = chunk["resourceLogs"].first
    agent_attrs = resource_log["resource"]["attributes"].reject { |a| a["key"] == "service.name" }
    resource_log["resource"]["attributes"] = flow_attrs(
      flow_resource("aixle_flow.agent.type" => "codex", "aixle_flow.agent.service.name" => "codex_exec",
                    "user.email" => email)
    ) + agent_attrs
    resource_log["scopeLogs"].first["logRecords"].each_with_index do |record, i|
      at = Time.current - (20 - i).minutes
      record["attributes"] << flow_attr("aixle_flow.record.id", "codex-rec-#{i}")
      record["attributes"].each do |a|
        a["value"] = { "stringValue" => at.utc.iso8601(3) } if a["key"] == "event.timestamp"
      end
      record["observedTimeUnixNano"] = flow_nanos(at)
    end
    chunk
  end

  # Copilot CLI spans (spec/fixtures/aixle_flow/copilot_cli_1.0.119_spans.json) as one
  # ResourceSpans entry with Flow's resource, times rebased so the last span ends a minute ago.
  def copilot_resource_spans(email: nil, resource: {})
    fixture = JSON.parse(Rails.root.join("spec/fixtures/aixle_flow/copilot_cli_1.0.119_spans.json").read)
    spans = fixture["scopeSpans"].flat_map { |scope| scope["spans"] }
    shift = flow_nanos(1.minute.ago).to_i - spans.map { |span| span["endTimeUnixNano"].to_i }.max
    spans.each do |span|
      %w[startTimeUnixNano endTimeUnixNano].each { |key| span[key] = (span[key].to_i + shift).to_s }
    end
    {
      "resource" => { "attributes" => flow_attrs(flow_resource(
        { "aixle_flow.agent.type" => "copilot_cli", "aixle_flow.agent.service.name" => "github-copilot",
          "service.version" => "1.0.119", "user.email" => email }.merge(resource)
      )) },
      "scopeSpans" => fixture["scopeSpans"]
    }
  end

  # Flow's session records (FLOW-358): one proxy log entry or transcript line per record,
  # the line itself in body.stringValue, on the session's resource with Flow's service name.
  def session_line_record(event_name, line, log_name:, id: SecureRandom.hex(16), at: Time.current)
    { "timeUnixNano" => flow_nanos(at),
      "attributes" => flow_attrs("event.name" => event_name, "aixle_flow.log.name" => log_name, "aixle_flow.record.id" => id),
      "body" => { "stringValue" => line.is_a?(String) ? line : line.to_json } }
  end

  def proxy_entry_record(body, host: "api.x.ai", path: "/v1/chat/completions", direction: "response",
                         status_code: 200, encoding: "text", id: SecureRandom.hex(16), at: Time.current)
    entry = { "ts" => at.utc.iso8601(6), "direction" => direction, "host" => host, "path" => path,
              "url" => "https://#{host}#{path}", "status_code" => status_code,
              "headers" => { "authorization" => "<redacted>", "content-type" => "application/json" },
              "content_length" => body.to_s.bytesize, "body_encoding" => encoding,
              "body" => encoding == "base64" ? Base64.strict_encode64(body.to_s) : body.to_s, "body_truncated" => false }
    session_line_record("aixle_flow.http_log", entry, log_name: "http.log", id: id, at: at)
  end

  def session_records_log(records, agent_type:, service_name:, email: nil)
    flow_resource_log(records: records, resource: { "aixle_flow.agent.type" => agent_type,
                                                    "aixle_flow.agent.service.name" => service_name,
                                                    "user.email" => email })
  end

  def fill_raw_fixture(chunk, email:, project_id:)
    resource = chunk["resourceLogs"].first
    resource["resource"]["attributes"].reject! do |a|
      (a["key"] == "user.email" && email.nil?) || (a["key"] == "insights.project.id" && project_id.nil?)
    end
    resource["resource"]["attributes"].each do |a|
      a["value"]["stringValue"] = email if a["key"] == "user.email"
      a["value"]["stringValue"] = project_id if a["key"] == "insights.project.id"
    end
    resource["scopeLogs"].first["logRecords"].each_with_index do |record, i|
      at = Time.current - (10 - i).minutes
      record["timeUnixNano"] = record["observedTimeUnixNano"] = flow_nanos(at)
      record["attributes"].each { |a| a["value"]["stringValue"] = at.utc.iso8601(3) if a["value"]["stringValue"] == "__TS__" }
    end
    chunk
  end

  def session_chunk_fixture(email: nil, project_id: nil)
    json = Rails.root.join("spec/fixtures/aixle_flow/session_chunk.json").read
    chunk = JSON.parse(json)
    resource = chunk["resourceLogs"].first
    resource["resource"]["attributes"].reject! do |a|
      (a["key"] == "user.email" && email.nil?) || (a["key"] == "insights.project.id" && project_id.nil?)
    end
    resource["resource"]["attributes"].each do |a|
      a["value"]["stringValue"] = email if a["key"] == "user.email"
      a["value"]["stringValue"] = project_id if a["key"] == "insights.project.id"
    end
    resource["scopeLogs"].first["logRecords"].each_with_index do |record, i|
      record["timeUnixNano"] = flow_nanos(Time.current - (i + 1).minutes)
    end
    chunk
  end
end

RSpec.configure { |config| config.include AixleFlowChunks }
