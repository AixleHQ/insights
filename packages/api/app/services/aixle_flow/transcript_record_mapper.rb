# frozen_string_literal: true

module AixleFlow
  # One transcript line Flow sends at session end (FLOW-358): resource service name
  # `aixle-flow-transcript`, `event.name = aixle_flow.transcript`, `aixle_flow.log.name` =
  # the stored file name, `body.stringValue` = the line as the CLI wrote it (Flow
  # docs/design/insights-otlp-relay.md §6). Transcripts repeat the session's prompts and tool
  # calls, which come from hooks; only their usage is read here.
  #
  # Antigravity (`<conversation id>.transcript.jsonl`): every model call is a
  # PLANNER_RESPONSE line with `model`, `input_tokens` (without cache reads),
  # `cache_read_tokens` and `output_tokens` (thinking included) — Flow's
  # AntigravityCliAdapter reads the same lines (checked on 1.5.13). One row per line,
  # priced from its tokens. Every other line is skipped by design.
  #
  # Kiro (`sess_<id>.messages.jsonl`): the session's running cost is a `session_metadata`
  # entry with key `creditSplit` ({main, delegated, auxiliary} credits), rewritten after every
  # model call; it covers both of Kiro's model APIs and already includes sub-agents
  # (`delegated`) and the proxy's `kiro:credits` (Flow's KiroCliAdapter#transcript_credits
  # reads the same; sub-agent files `sess_<id>.sub-<uuid>.jsonl` are not added). One row per
  # Kiro session (`kiro-session:<sess id>`) holds the highest total seen × the included-credit
  # rate: a lower or equal total (an older line, a re-send) never replaces it, so re-sent or
  # out-of-order chunks and a restored Flow session that continues the Kiro session never
  # double-count. The cost lands on the time of that total.
  #
  # Kiro's `assistant` lines (not `Reasoning`) also give a reply row each (task 10).
  #
  # Nothing but these counts, the model and ids is kept in the rows. A PLANNER_RESPONSE's
  # `content` (the reply) also gives an assistant_response row whose text goes only to the
  # risk scan (task 09); `thinking` and `tool_calls` are never read.
  class TranscriptRecordMapper < RawRecordMapper
    SERVICE_NAME = "aixle-flow-transcript"
    EVENT_NAME = "aixle_flow.transcript"

    ANTIGRAVITY_AGENT = "antigravity_cli"
    KIRO_AGENT = "kiro_cli"
    KIRO_MAIN_LOG = /\A(?<session>sess_[\w-]{1,128})\.messages\.jsonl\z/
    CREDIT_SPLIT_KEY = "creditSplit"
    KIRO_TOTAL_KEY = "kiro_credits_total"
    ANTIGRAVITY_LOG = /\A(?<conversation>[\w-]{1,128})\.transcript\.jsonl\z/
    PLANNER_RESPONSE = "PLANNER_RESPONSE"
    MAX_TEXT_CHARS = SpanMapper::MAX_TEXT_CHARS

    def call
      raise Invalid, "record is not an object" unless @record.is_a?(Hash)

      @attrs = OtlpAttributes.to_h(@record["attributes"])
      record_id = self.class.record_id(@attrs) || raise(Invalid, "#{DEDUP_KEY} missing")
      @line = transcript_line

      case agent_type.to_s
      when ANTIGRAVITY_AGENT then antigravity_row(record_id)
      when KIRO_AGENT then kiro_reply?(@line) ? kiro_reply_row(record_id) : kiro_session_row
      else raise Skipped, "ignored_transcript_line"
      end
    end

    private

    def log_name = @attrs["aixle_flow.log.name"].to_s

    def transcript_line
      text = @record.dig("body", "stringValue")
      line = text.is_a?(String) ? JSON.parse(text) : nil
      raise Invalid, "transcript line is not a JSON object" unless line.is_a?(Hash)

      line
    rescue JSON::ParserError
      raise Invalid, "transcript line is not a JSON object"
    end

    def antigravity_row(record_id)
      match = log_name.match(ANTIGRAVITY_LOG)
      raise Skipped, "ignored_transcript_line" unless match && @line["type"] == PLANNER_RESPONSE

      input = @line["input_tokens"]
      output = @line["output_tokens"]
      raise Skipped, "no_usage" if input.nil? && output.nil?

      @extra_rows = antigravity_reply(record_id, match[:conversation])
      build_row(record_id, {
        event_type: "api_request",
        model: @line["model"].is_a?(String) ? @line["model"] : nil,
        tokens_in: input,
        tokens_out: output,
        cache_read_tokens: @line["cache_read_tokens"],
        occurred_at: line_time("created_at"),
        metadata: {
          "antigravity_conversation_id" => match[:conversation],
          "antigravity_step_index" => @line["step_index"],
          "aixle_flow_log_name" => log_name
        }.compact
      })
    end

    # The reply of the call (task 09): Antigravity's hooks carry no model output, so the
    # transcript is its only source. A row without usage; the text only in the scan payload.
    def antigravity_reply(record_id, conversation)
      text = @line["content"]
      return [] unless text.is_a?(String) && text.strip.present?

      row = build_row("#{record_id}:response", {
        event_type: "assistant_response",
        model: @line["model"].is_a?(String) ? @line["model"] : nil,
        occurred_at: line_time("created_at"),
        metadata: {
          "antigravity_conversation_id" => conversation,
          "antigravity_step_index" => @line["step_index"],
          "aixle_flow_log_name" => log_name
        }.compact
      })
      payload = {
        "timeUnixNano" => @record["timeUnixNano"].to_s,
        "attributes" => [],
        "metadata" => { "assistant_text" => text.first(MAX_TEXT_CHARS), "event.name" => "assistant_response",
                        "antigravity_conversation_id" => conversation }
      }
      [ [ row, payload ] ]
    end

    def kiro_session_row
      match = log_name.match(KIRO_MAIN_LOG)
      split = credit_split
      raise Skipped, "ignored_transcript_line" unless match && split

      total = split.values.sum(BigDecimal("0"))
      unique = "kiro-session:#{match[:session]}"
      raise Skipped, "superseded" if stored_kiro_total(unique) >= total

      build_row(unique, {
        event_type: "other",
        cost_usd: (total * BigDecimal(OtelEvents::KiroEventBuilder::USD_PER_INCLUDED_CREDIT.to_s)).round(8),
        occurred_at: line_time("timestamp"),
        metadata: {
          "kiro_session_id" => match[:session],
          KIRO_TOTAL_KEY => total.to_f,
          "kiro_credits_main" => split["main"]&.to_f,
          "kiro_credits_delegated" => split["delegated"]&.to_f,
          "kiro_credits_auxiliary" => split["auxiliary"]&.to_f,
          "otel_event_name" => "kiro.session_cost",
          "aixle_flow_log_name" => log_name
        }.compact
      })
    end

    # Kiro's reply (task 10): its Stop hook carries none. An `assistant` line of the main
    # transcript whose `operationType` is not `Reasoning` (Kiro writes thinking as its own
    # assistant line) holds the text in `content`. One assistant_response row per line,
    # no usage; the text only in the scan payload. Format from public Kiro session parsers
    # (las-pinter/companion-agents, getagentseal/codeburn); Kiro documents none.
    def kiro_reply?(line)
      payload = line["payload"]
      payload.is_a?(Hash) && payload["type"] == "assistant" && payload["operationType"] != "Reasoning"
    end

    def kiro_reply_row(record_id)
      match = log_name.match(KIRO_MAIN_LOG)
      text = @line.dig("payload", "content")
      raise Skipped, "ignored_transcript_line" unless match && text.is_a?(String) && text.strip.present?

      @scan_payload = {
        "timeUnixNano" => @record["timeUnixNano"].to_s,
        "attributes" => [],
        "metadata" => { "assistant_text" => text.first(MAX_TEXT_CHARS), "event.name" => "assistant_response",
                        "kiro_session_id" => match[:session] }
      }
      build_row(record_id, {
        event_type: "assistant_response",
        occurred_at: line_time("timestamp"),
        metadata: { "kiro_session_id" => match[:session], "aixle_flow_log_name" => log_name,
                    "otel_event_name" => "kiro.assistant" }
      })
    end

        def credit_split
      payload = @line["payload"]
      return nil unless payload.is_a?(Hash) && payload["type"] == "session_metadata" && payload["key"] == CREDIT_SPLIT_KEY

      split = payload["value"]
      return nil unless split.is_a?(Hash) && split.any? && split.values.all? { |v| v.is_a?(Numeric) && v.finite? && v >= 0 }

      split.transform_values { |v| BigDecimal(v.to_s) }
    end

    # The session's stored row, found through the dedup table's unique index (the keys
    # LogsIngest#persist writes) rather than a metadata scan of every Kiro event.
    def stored_kiro_total(unique)
      event_id = ConnectorEventDedup.where(
        organization_id: @connector.organization_id, tool_name: "aixle_flow",
        event_type: "other", unique_key: DEDUP_KEY, unique_value: unique
      ).pick(:tool_event_id)
      return BigDecimal("0") unless event_id

      ToolEvent.where(id: event_id).pick(Arel.sql("(metadata->>'#{KIRO_TOTAL_KEY}')::numeric")).to_d
    end

    # The record's time (Flow sets it from the line), else the line's own field.
    def line_time(field)
      nanos = Integer(@record["timeUnixNano"].to_s, exception: false)
      return Time.at(Rational(nanos, 1_000_000_000)).utc if nanos&.positive?

      Time.iso8601(@line[field].to_s)
    rescue ArgumentError
      raise Invalid, "record time is not a valid timestamp"
    end
  end
end
