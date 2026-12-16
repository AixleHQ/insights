# frozen_string_literal: true

module AixleFlow
  # One OTLP span relayed by Flow -> a BatchConnectorUpsert row (FLOW-358). Only Copilot CLI
  # reports usage in spans (it has no logs), on its `chat` spans; every other span is
  # Skipped by design (`invoke_agent` repeats its turn's total, `execute_tool`, `plan`,
  # `session.*` carry none), as are the spans of any other runtime (their usage comes from
  # their logs).
  #
  # Copilot CLI `chat` span (GitHub's OpenTelemetry reference, CLI 1.0.119):
  # - model: gen_ai.response.model, else gen_ai.request.model;
  # - gen_ai.usage.input_tokens INCLUDES cache read and cache write: both are subtracted;
  # - cache write is gen_ai.usage.cache_write.input_tokens (cache_creation.* before ~1.0.100);
  # - cost: github.copilot.nano_aiu (10^9 per AI credit) x COPILOT_USD_PER_AI_CREDIT, the
  #   rate Flow reports (COPILOT_AI_CREDIT_USD, $0.01); absent under BYOK, then priced from
  #   tokens like any row without a reported cost.
  #
  # Reuses RawRecordMapper's row building (attribution, pricing, metadata, bounds).
  #
  # Turn text (task 08): the root `invoke_agent` span of a turn (no parent) carries, with
  # content capture on, gen_ai.input.messages (the user's message) and
  # gen_ai.output.messages (the reply), GenAI-semconv messages as a JSON string or a
  # structured value. SpanMapper.turn makes a `user_prompt` and an `assistant_response` row
  # without usage; their text goes only to the risk scan (scan payload `prompt_text` /
  # `assistant_text`), never to the row. Sub-agent `invoke_agent` spans (a delegation the
  # model wrote) and `chat` spans (the whole conversation, every call) are not read for text.
  class SpanMapper < RawRecordMapper
    COPILOT_AGENT = "copilot_cli"
    CHAT_OPERATION = "chat"
    NANO_AIU_PER_CREDIT = 1_000_000_000
    COPILOT_USD_PER_AI_CREDIT = BigDecimal(ENV.fetch("COPILOT_AI_CREDIT_USD", "0.01"))
    RECORD_ID_PREFIX = "span:"
    INVOKE_AGENT_OPERATION = "invoke_agent"
    MAX_TEXT_CHARS = 200_000

    # Span attributes kept in metadata (short ids and flags only).
    SPAN_METADATA = {
      "gen_ai.conversation.id" => "gen_ai_conversation_id",
      "github.copilot.turn_id" => "copilot_turn_id",
      "github.copilot.interaction_id" => "copilot_interaction_id",
      "github.copilot.request.type" => "copilot_request_type",
      "github.copilot.initiator" => "copilot_initiator",
      "gen_ai.usage.reasoning.output_tokens" => "reasoning_output_tokens",
      "github.copilot.nano_aiu" => "copilot_nano_aiu"
    }.freeze

    # [[row, scan_payload], …] for a root invoke_agent span of Copilot CLI with captured text;
    # Skipped otherwise.
    def self.turn(**kwargs)
      new(**kwargs).turn
    end

    def self.root_invoke_agent?(span, resource_attributes)
      return false unless span.is_a?(Hash) && resource_attributes["aixle_flow.agent.type"] == COPILOT_AGENT
      return false if span["parentSpanId"].to_s.delete("0").present?

      OtlpAttributes.to_h(span["attributes"])["gen_ai.operation.name"] == INVOKE_AGENT_OPERATION
    end

    def turn
      raise Skipped, "not_a_usage_span" unless self.class.root_invoke_agent?(@record, @resource)

      @attrs = OtlpAttributes.to_h(@record["attributes"])
      base_id = span_record_id || raise(Invalid, "traceId or spanId missing")
      prompt = PromptText.clean(last_text(messages(@attrs["gen_ai.input.messages"]), "user"))
      reply = all_text(messages(@attrs["gen_ai.output.messages"]))
      rows = []
      rows << turn_row("#{base_id}:prompt", "user_prompt", "prompt_text", prompt) if prompt
      rows << turn_row("#{base_id}:response", "assistant_response", "assistant_text", reply) if reply
      raise Skipped, "no_usage" if rows.empty?

      rows
    end

    def call
      raise Invalid, "span is not an object" unless @record.is_a?(Hash)
      raise Skipped, "not_a_usage_span" unless @resource["aixle_flow.agent.type"] == COPILOT_AGENT

      @attrs = OtlpAttributes.to_h(@record["attributes"])
      raise Skipped, "not_a_usage_span" unless @attrs["gen_ai.operation.name"] == CHAT_OPERATION

      record_id = span_record_id || raise(Invalid, "traceId or spanId missing")
      params = chat_params
      raise Skipped, "no_usage" if params[:tokens_in].nil? && params[:tokens_out].nil?

      @credit_cost = !params[:cost_usd].nil?
      build_row(record_id, params)
    end

    private

    def span_record_id
      trace = @record["traceId"].to_s
      span = @record["spanId"].to_s
      return nil unless trace.match?(/\A\h{1,64}\z/) && span.match?(/\A\h{1,32}\z/)

      "#{RECORD_ID_PREFIX}#{trace}:#{span}"
    end

    def chat_params
      cache_read = count(@attrs["gen_ai.usage.cache_read.input_tokens"])
      cache_write = count(@attrs["gen_ai.usage.cache_write.input_tokens"] ||
                          @attrs["gen_ai.usage.cache_creation.input_tokens"])
      input = count(@attrs["gen_ai.usage.input_tokens"])
      # Copilot's input includes both caches: when it reports input, a cache it does not
      # name was 0, not unknown (task 08: unknown showed "Token counts were not reported").
      if input
        cache_read ||= 0
        cache_write ||= 0
      end

      {
        event_type: "api_request",
        model: @attrs["gen_ai.response.model"].presence || @attrs["gen_ai.request.model"],
        tokens_in: input && [ input - cache_read.to_i - cache_write.to_i, 0 ].max,
        tokens_out: count(@attrs["gen_ai.usage.output_tokens"]),
        cache_read_tokens: cache_read,
        cache_write_tokens: cache_write,
        cost_usd: credit_cost(@attrs["github.copilot.nano_aiu"]),
        duration_ms: duration_ms,
        occurred_at: span_time,
        metadata: span_metadata
      }
    end

    def turn_row(record_id, event_type, text_key, text)
      row = build_row(record_id, {
        event_type: event_type,
        model: @attrs["gen_ai.response.model"].presence || @attrs["gen_ai.request.model"],
        occurred_at: span_time,
        metadata: span_metadata
      })
      payload = {
        "timeUnixNano" => @record["endTimeUnixNano"].to_s,
        "attributes" => [],
        "metadata" => { text_key => text, "event.name" => event_type,
                        "gen_ai.conversation.id" => @attrs["gen_ai.conversation.id"] }.compact
      }
      [ row, payload ]
    end

    # GenAI-semconv messages from a JSON string or an already structured value; [] otherwise.
    def messages(value)
      value = JSON.parse(value) if value.is_a?(String)
      value = [ value ] if value.is_a?(Hash)
      value.is_a?(Array) ? value.select { |message| message.is_a?(Hash) } : []
    rescue JSON::ParserError
      []
    end

    def last_text(list, role)
      text = list.reverse.lazy.select { |message| message["role"].to_s == role }.map { |message| message_text(message) }
                 .find(&:present?)
      cap(text)
    end

    def all_text(list)
      cap(list.map { |message| message_text(message) }.select(&:present?).join("\n\n").presence)
    end

    # Text parts only (tool calls, reasoning, files are not text); a plain `content` string too.
    def message_text(message)
      return message["content"] if message["content"].is_a?(String)

      Array(message["parts"]).filter_map do |part|
        next unless part.is_a?(Hash) && part["type"].to_s == "text"

        content = part["content"] || part["text"]
        content if content.is_a?(String)
      end.join("\n")
    end

    def cap(text)
      return nil if text.blank? || !ContentFilter.storable_string?(text)

      text.length > MAX_TEXT_CHARS ? text[0, MAX_TEXT_CHARS] : text
    end

    # nil for a missing value; Invalid (via token_count) for a value that is not a count.
    def count(value)
      value.nil? ? nil : token_count(value, "token count")
    end

    def credit_cost(nano_aiu)
      return nil if nano_aiu.nil?

      credits = BigDecimal(nano_aiu.to_s, exception: false)
      raise Invalid, "github.copilot.nano_aiu is not a number" if credits.nil? || !credits.finite? || credits.negative?

      (credits / NANO_AIU_PER_CREDIT * COPILOT_USD_PER_AI_CREDIT).round(8)
    end

    def duration_ms
      start = Integer(@record["startTimeUnixNano"].to_s, exception: false)
      finish = Integer(@record["endTimeUnixNano"].to_s, exception: false)
      return nil unless start && finish && finish >= start

      (finish - start) / 1_000_000
    end

    def span_time
      nanos = Integer((@record["endTimeUnixNano"].presence || @record["startTimeUnixNano"]).to_s, exception: false)
      raise Invalid, "span time is not a valid timestamp" if nanos.nil? || nanos <= 0

      Time.at(Rational(nanos, 1_000_000_000)).utc
    end

    def span_metadata
      metadata = SPAN_METADATA.each_with_object({}) do |(attr, key), out|
        value = @attrs[attr]
        out[key] = value unless value.nil? || value.is_a?(Hash) || value.is_a?(Array)
      end
      metadata.merge("otel_span_name" => @record["name"].to_s.truncate(RecordMapper::MAX_STRING, omission: ""))
    end

    # AI credits, not a token price: billing shows the basis Flow reports for Kiro credits.
    def cost_basis(cost, cost_source, tool)
      return "credits" if @credit_cost && cost_source == "client" && !cost.nil?

      super
    end
  end
end
