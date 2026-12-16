# frozen_string_literal: true

module BedrockInvocationLogs
  class RecordParser
    ParsedRecord = Struct.new(
      :request_id, :model_id, :message_id, :occurred_at, :identity_arn, :inference_profile_arn,
      :tokens_in, :tokens_out, :cache_read_tokens, :cache_write_tokens,
      :request_text, :response_text,
      keyword_init: true
    )

    INFERENCE_PROFILE_ARN_PREFIX = "arn:aws:bedrock:"
    SYSTEM_REMINDER_PREFIX = "<system-reminder>"
    BODY_KEYS = {
      "input" => %w[inputBodyJson inputBodyS3Path],
      "output" => %w[outputBodyJson outputBodyS3Path]
    }.freeze

    def self.call(raw_event, region: nil, resolve_s3_bodies: false)
      new(raw_event, region: region, resolve_s3_bodies: resolve_s3_bodies).call
    end

    def initialize(raw_event, region: nil, resolve_s3_bodies: false)
      @raw_event = raw_event
      @region = region
      @resolve_s3_bodies = resolve_s3_bodies
    end

    def call
      body = JSON.parse(@raw_event.message)
      return log_and_skip("log message did not parse to a JSON object") unless body.is_a?(Hash)

      build_parsed_record(body)
    rescue JSON::ParserError => e
      log_and_skip("unparseable log event message: #{e.message}")
    rescue StandardError => e
      log_and_skip("unexpected error parsing log event: #{e.message}")
    end

    private

    def build_parsed_record(body)
      input_body = resolve_body(body, "input")
      output_body = resolve_body(body, "output")
      message = extract_message(output_body)

      ParsedRecord.new(
        request_id: body["requestId"],
        model_id: message&.dig("model"),
        message_id: message&.dig("id"),
        occurred_at: event_time,
        identity_arn: body.dig("identity", "arn"),
        inference_profile_arn: inference_profile_arn(body),
        tokens_in: body.dig("input", "inputTokenCount"),
        tokens_out: body.dig("output", "outputTokenCount"),
        cache_read_tokens: body.dig("input", "cacheReadInputTokenCount"),
        cache_write_tokens: body.dig("input", "cacheWriteInputTokenCount"),
        request_text: request_text(input_body),
        response_text: response_text(output_body)
      )
    end

    def resolve_body(body, direction)
      section = body[direction]
      return nil unless section.is_a?(Hash)

      inline_key, s3_key = BODY_KEYS.fetch(direction)
      inline = section[inline_key]
      return inline unless inline.nil?

      return nil unless @resolve_s3_bodies

      s3_path = section[s3_key]
      return nil if s3_path.blank?

      S3BodyFetcher.call(s3_path, region: @region)
    end

    def request_text(input_body)
      return nil unless input_body.is_a?(Hash)

      messages = input_body["messages"]
      return nil unless messages.is_a?(Array)

      message = messages.reverse_each.find { |m| m.is_a?(Hash) && m["role"] == "user" && human_text_blocks(m["content"]).any? }
      return nil unless message

      human_text_blocks(message["content"]).map { |b| b["text"] }.join("\n").presence
    end

    def text_blocks(content)
      return [] unless content.is_a?(Array)

      content.select { |block| block.is_a?(Hash) && block["type"] == "text" }
    end

    def human_text_blocks(content)
      text_blocks(content).reject { |b| b["text"].to_s.start_with?(SYSTEM_REMINDER_PREFIX) }
    end

    def response_text(output_body)
      case output_body
      when Array
        output_body.filter_map { |chunk| text_delta(chunk) }.join.presence || thinking_and_tool_use_summary(output_body)
      when Hash
        text_blocks(output_body["content"]).map { |b| b["text"] }.join("\n").presence
      end
    end

    def text_delta(chunk)
      return nil unless chunk.is_a?(Hash) && chunk["type"] == "content_block_delta"

      delta = chunk["delta"]
      return nil unless delta.is_a?(Hash) && delta["type"] == "text_delta"

      delta["text"]
    end

    def thinking_and_tool_use_summary(output_body)
      parts = []
      thinking = output_body.filter_map { |chunk| thinking_delta(chunk) }.join.presence
      parts << "[thinking] #{thinking}" if thinking
      parts.concat(tool_use_summaries(output_body))
      parts.join("\n").presence
    end

    def thinking_delta(chunk)
      return nil unless chunk.is_a?(Hash) && chunk["type"] == "content_block_delta"

      delta = chunk["delta"]
      return nil unless delta.is_a?(Hash) && delta["type"] == "thinking_delta"

      delta["thinking"]
    end

    def tool_use_summaries(output_body)
      tool_use_starts(output_body).map do |start|
        index = start["index"]
        name = start.dig("content_block", "name")
        input_json = tool_use_input_json(output_body, index)
        "[tool_use: #{name}] #{input_json}".strip
      end
    end

    def tool_use_starts(output_body)
      output_body.select do |chunk|
        chunk.is_a?(Hash) && chunk["type"] == "content_block_start" && chunk.dig("content_block", "type") == "tool_use"
      end
    end

    def tool_use_input_json(output_body, index)
      output_body.filter_map do |chunk|
        next unless chunk.is_a?(Hash) && chunk["type"] == "content_block_delta" && chunk["index"] == index

        delta = chunk["delta"]
        delta["partial_json"] if delta.is_a?(Hash) && delta["type"] == "input_json_delta"
      end.join
    end

    def extract_message(output_body)
      case output_body
      when Array
        output_body.find { |chunk| chunk.is_a?(Hash) && chunk["type"] == "message_start" }&.dig("message")
      when Hash
        output_body
      end
    end

    def inference_profile_arn(body)
      model_id = body["modelId"]
      model_id if model_id.is_a?(String) && model_id.start_with?(INFERENCE_PROFILE_ARN_PREFIX)
    end

    def event_time
      return nil if @raw_event.timestamp.blank?

      Time.zone.at(@raw_event.timestamp / 1000.0)
    end

    def log_and_skip(message)
      Rails.logger.warn("[BedrockInvocationLogs::RecordParser] Skipping log event: #{message}")
      nil
    end
  end
end
