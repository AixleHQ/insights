# frozen_string_literal: true

require "rails_helper"

RSpec.describe BedrockInvocationLogs::RecordParser do
  def build_event(message:, timestamp: 1_753_344_000_000)
    Struct.new(:message, :timestamp).new(message, timestamp)
  end

  def streaming_message(model: "claude-sonnet-4-6", model_id: "arn:aws:bedrock:us-east-1:123456789012:application-inference-profile/exampleprof1")
    {
      requestId: "ed682012-a6cb-4604-8df9-683fc125815a",
      operation: "InvokeModelWithResponseStream",
      modelId: model_id,
      inferenceRegion: "us-east-2",
      identity: { arn: "arn:aws:sts::123456789012:assumed-role/AWSReservedSSO_Example-AI-<AWS_PROFILE>_x/dev@example.com" },
      input: { inputContentType: "application/json", inputTokenCount: 3, cacheReadInputTokenCount: 0, cacheWriteInputTokenCount: 30_851 },
      output: {
        outputContentType: "application/json",
        outputTokenCount: 115,
        outputBodyJson: [
          {
            type: "message_start",
            message: {
              model: model,
              id: "msg_bdrk_016uFrt7spcAzUQjRUGMeyjS",
              type: "message",
              role: "assistant",
              usage: { input_tokens: 3, cache_creation_input_tokens: 30_851, cache_read_input_tokens: 0, output_tokens: 8 }
            }
          },
          { type: "content_block_delta", index: 0, delta: { type: "thinking_delta", thinking: "placeholder" } },
          { type: "message_delta", delta: { stop_reason: "tool_use" }, usage: { output_tokens: 115 } },
          { type: "message_stop" }
        ]
      },
      schemaType: "ModelInvocationLog",
      schemaVersion: "1.0"
    }
  end

  describe ".call" do
    it "extracts every field from a real-shaped streaming, profile-routed record" do
      result = described_class.call(build_event(message: streaming_message.to_json))

      expect(result.request_id).to eq("ed682012-a6cb-4604-8df9-683fc125815a")
      expect(result.model_id).to eq("claude-sonnet-4-6")
      expect(result.message_id).to eq("msg_bdrk_016uFrt7spcAzUQjRUGMeyjS")
      expect(result.identity_arn).to eq("arn:aws:sts::123456789012:assumed-role/AWSReservedSSO_Example-AI-<AWS_PROFILE>_x/dev@example.com")
      expect(result.inference_profile_arn).to eq("arn:aws:bedrock:us-east-1:123456789012:application-inference-profile/exampleprof1")
      expect(result.tokens_in).to eq(3)
      expect(result.tokens_out).to eq(115)
      expect(result.cache_write_tokens).to eq(30_851)
      expect(result.cache_read_tokens).to eq(0)
    end

    it "returns nil inference_profile_arn for a direct (non-profile) invocation" do
      message = streaming_message(model_id: "anthropic.claude-sonnet-4-6-20260101-v1:0")

      result = described_class.call(build_event(message: message.to_json))

      expect(result.inference_profile_arn).to be_nil
      expect(result.model_id).to eq("claude-sonnet-4-6")
    end

    it "extracts the model from a Hash-shaped (non-streaming) outputBodyJson" do
      message = {
        requestId: "req-1",
        modelId: "anthropic.claude-sonnet-4-6-20260101-v1:0",
        output: { outputTokenCount: 50, outputBodyJson: { model: "claude-sonnet-4-6", id: "msg_bdrk_abc" } },
        input: { inputTokenCount: 10 }
      }.to_json

      result = described_class.call(build_event(message: message))

      expect(result.model_id).to eq("claude-sonnet-4-6")
      expect(result.message_id).to eq("msg_bdrk_abc")
      expect(result.tokens_in).to eq(10)
      expect(result.tokens_out).to eq(50)
    end

    it "returns nil model_id and message_id when the streaming array has no message_start chunk" do
      message = { requestId: "req-1", output: { outputBodyJson: [ { type: "message_stop" } ] } }.to_json

      result = described_class.call(build_event(message: message))

      expect(result.model_id).to be_nil
      expect(result.message_id).to be_nil
    end

    it "derives occurred_at from the raw CloudWatch event timestamp, not the message body" do
      event = build_event(message: streaming_message.to_json, timestamp: 1_753_344_000_000)

      result = described_class.call(event)

      expect(result.occurred_at).to eq(Time.zone.at(1_753_344_000_000 / 1000.0))
    end

    it "returns nil occurred_at when the raw event has no timestamp" do
      message = { requestId: "req-1" }.to_json
      event = build_event(message: message, timestamp: nil)

      result = described_class.call(event)

      expect(result.occurred_at).to be_nil
    end

    it "does not fabricate token values when the log record has no input/output blocks" do
      message = { requestId: "req-1" }.to_json

      result = described_class.call(build_event(message: message))

      expect(result.tokens_in).to be_nil
      expect(result.tokens_out).to be_nil
      expect(result.cache_read_tokens).to be_nil
      expect(result.cache_write_tokens).to be_nil
    end

    it "returns nil and logs a warning instead of raising on unparseable JSON" do
      expect(Rails.logger).to receive(:warn).with(/Skipping log event/)

      result = described_class.call(build_event(message: "not json {{{"))

      expect(result).to be_nil
    end

    it "returns nil when the message parses to a non-Hash JSON value" do
      result = described_class.call(build_event(message: "[1, 2, 3]"))

      expect(result).to be_nil
    end

    it "returns nil model_id instead of raising when outputBodyJson is neither Array nor Hash" do
      message = { requestId: "req-1", output: { outputBodyJson: "unexpected-string-shape" } }.to_json

      result = described_class.call(build_event(message: message))

      expect(result.model_id).to be_nil
      expect(result.message_id).to be_nil
    end

    context "request_text and response_text" do
      def message_with_body(messages:, output_body:)
        {
          requestId: "req-1",
          input: { inputBodyJson: { messages: messages } },
          output: { outputBodyJson: output_body }
        }.to_json
      end

      it "extracts request_text from the last message with a text block, skipping a trailing tool_result-only message" do
        messages = [
          { role: "user", content: [ { type: "text", text: "please fix the bug" } ] },
          { role: "assistant", content: [ { type: "text", text: "ok, using a tool" }, { type: "tool_use" } ] },
          { role: "user", content: [ { type: "tool_result", content: "file contents here" } ] }
        ]

        result = described_class.call(build_event(message: message_with_body(messages: messages, output_body: [])))

        expect(result.request_text).to eq("please fix the bug")
      end

      it "joins multiple text blocks within the selected message" do
        messages = [
          { role: "user", content: [ { type: "text", text: "part one" }, { type: "text", text: "part two" } ] }
        ]

        result = described_class.call(build_event(message: message_with_body(messages: messages, output_body: [])))

        expect(result.request_text).to eq("part one\npart two")
      end

      it "excludes <system-reminder>-wrapped blocks so they don't bury the human prompt" do
        messages = [
          {
            role: "user",
            content: [
              { type: "text", text: "<system-reminder>\nAvailable deferred tools...\n</system-reminder>" },
              { type: "text", text: "<system-reminder>\nCLAUDE.md context...\n</system-reminder>" },
              { type: "text", text: "Test prompt text saving" }
            ]
          }
        ]

        result = described_class.call(build_event(message: message_with_body(messages: messages, output_body: [])))

        expect(result.request_text).to eq("Test prompt text saving")
      end

      it "walks back to an earlier message when the most recent user message is only reminder blocks" do
        messages = [
          { role: "user", content: [ { type: "text", text: "real earlier prompt" } ] },
          { role: "assistant", content: [ { type: "text", text: "ok" } ] },
          { role: "user", content: [ { type: "text", text: "<system-reminder>\nsome mid-session reminder\n</system-reminder>" } ] }
        ]

        result = described_class.call(build_event(message: message_with_body(messages: messages, output_body: [])))

        expect(result.request_text).to eq("real earlier prompt")
      end

      it "returns nil request_text when no message has a text block" do
        messages = [
          { role: "user", content: [ { type: "tool_result", content: "output" } ] }
        ]

        result = described_class.call(build_event(message: message_with_body(messages: messages, output_body: [])))

        expect(result.request_text).to be_nil
      end

      it "returns nil request_text when inputBodyJson has no messages array" do
        message = { requestId: "req-1", input: { inputBodyJson: {} } }.to_json

        result = described_class.call(build_event(message: message))

        expect(result.request_text).to be_nil
      end

      it "reconstructs response_text by concatenating text_delta chunks, skipping signature_delta" do
        output_body = [
          { type: "content_block_start" },
          { type: "content_block_delta", index: 0, delta: { type: "signature_delta", signature: "abc" } },
          { type: "content_block_delta", index: 1, delta: { type: "text_delta", text: "The auth set" } },
          { type: "content_block_delta", index: 1, delta: { type: "text_delta", text: "up obtains" } },
          { type: "message_stop" }
        ]

        result = described_class.call(build_event(message: message_with_body(messages: [], output_body: output_body)))

        expect(result.response_text).to eq("The auth setup obtains")
      end

      it "returns nil response_text when the streaming array has no text_delta chunks" do
        output_body = [ { type: "content_block_start" }, { type: "message_stop" } ]

        result = described_class.call(build_event(message: message_with_body(messages: [], output_body: output_body)))

        expect(result.response_text).to be_nil
      end

      it "falls back to a thinking + tool_use summary when there's no text_delta at all" do
        output_body = [
          { type: "content_block_start", index: 0, content_block: { type: "thinking", thinking: "", signature: "" } },
          { type: "content_block_delta", index: 0, delta: { type: "thinking_delta", thinking: "The user wants" } },
          { type: "content_block_delta", index: 0, delta: { type: "thinking_delta", thinking: " me to run a security review." } },
          { type: "content_block_delta", index: 0, delta: { type: "signature_delta", signature: "sig" } },
          { type: "content_block_stop", index: 0 },
          { type: "content_block_start", index: 1, content_block: { type: "tool_use", id: "toolu_1", name: "Skill", input: {} } },
          { type: "content_block_delta", index: 1, delta: { type: "input_json_delta", partial_json: "" } },
          { type: "content_block_delta", index: 1, delta: { type: "input_json_delta", partial_json: "{\"skill\": \"security-review" } },
          { type: "content_block_delta", index: 1, delta: { type: "input_json_delta", partial_json: "\"}" } },
          { type: "content_block_stop", index: 1 },
          { type: "message_stop" }
        ]

        result = described_class.call(build_event(message: message_with_body(messages: [], output_body: output_body)))

        expect(result.response_text).to eq(
          "[thinking] The user wants me to run a security review.\n" \
          "[tool_use: Skill] {\"skill\": \"security-review\"}"
        )
      end

      it "prefers the plain-text response over thinking/tool_use when both are present" do
        output_body = [
          { type: "content_block_delta", index: 0, delta: { type: "thinking_delta", thinking: "reasoning..." } },
          { type: "content_block_delta", index: 1, delta: { type: "text_delta", text: "here's the answer" } },
          { type: "message_stop" }
        ]

        result = described_class.call(build_event(message: message_with_body(messages: [], output_body: output_body)))

        expect(result.response_text).to eq("here's the answer")
      end

      it "summarizes a tool_use call with no thinking beforehand" do
        output_body = [
          { type: "content_block_start", index: 0, content_block: { type: "tool_use", id: "toolu_1", name: "Bash", input: {} } },
          { type: "content_block_delta", index: 0, delta: { type: "input_json_delta", partial_json: "{\"command\": \"ls\"}" } },
          { type: "content_block_stop", index: 0 },
          { type: "message_stop" }
        ]

        result = described_class.call(build_event(message: message_with_body(messages: [], output_body: output_body)))

        expect(result.response_text).to eq('[tool_use: Bash] {"command": "ls"}')
      end

      it "extracts response_text from a non-streaming Hash-shaped outputBodyJson" do
        output_body = { content: [ { type: "text", text: "hello" }, { type: "tool_use" } ] }

        result = described_class.call(build_event(message: message_with_body(messages: [], output_body: output_body)))

        expect(result.response_text).to eq("hello")
      end

      it "returns nil request_text and response_text when neither body is present" do
        message = { requestId: "req-1" }.to_json

        result = described_class.call(build_event(message: message))

        expect(result.request_text).to be_nil
        expect(result.response_text).to be_nil
      end

      it "does not blow up on a record with no message_start chunk but real text_delta chunks" do
        messages = [
          { role: "user", content: [ { type: "tool_result", content: "file contents" } ] }
        ]
        output_body = [
          { type: "content_block_delta", index: 0, delta: { type: "signature_delta", signature: "sig" } },
          { type: "content_block_delta", index: 1, delta: { type: "text_delta", text: "answer text" } },
          { type: "message_stop", "amazon-bedrock-invocationMetrics": { inputTokenCount: 2, outputTokenCount: 296 } }
        ]

        result = described_class.call(build_event(message: message_with_body(messages: messages, output_body: output_body)))

        expect(result.model_id).to be_nil
        expect(result.message_id).to be_nil
        expect(result.request_text).to be_nil
        expect(result.response_text).to eq("answer text")
      end
    end

    context "S3-fallback body resolution" do
      def message_with_s3_paths(input_s3_path: nil, output_s3_path: nil, input_body_json: nil, output_body_json: nil)
        {
          requestId: "req-1",
          input: { inputBodyJson: input_body_json, inputBodyS3Path: input_s3_path }.compact,
          output: { outputBodyJson: output_body_json, outputBodyS3Path: output_s3_path }.compact
        }.to_json
      end

      it "does not call S3BodyFetcher when resolve_s3_bodies is false (the default)" do
        expect(BedrockInvocationLogs::S3BodyFetcher).not_to receive(:call)

        message = message_with_s3_paths(input_s3_path: "s3://bucket/input.json")
        result = described_class.call(build_event(message: message))

        expect(result.request_text).to be_nil
      end

      it "resolves request_text from the fetched S3 body when inputBodyJson is absent and resolve_s3_bodies is true" do
        fetched_body = { "messages" => [ { "role" => "user", "content" => [ { "type" => "text", "text" => "recovered prompt" } ] } ] }
        allow(BedrockInvocationLogs::S3BodyFetcher).to receive(:call)
          .with("s3://bucket/input.json", region: "us-east-1").and_return(fetched_body)

        message = message_with_s3_paths(input_s3_path: "s3://bucket/input.json")
        result = described_class.call(build_event(message: message), region: "us-east-1", resolve_s3_bodies: true)

        expect(result.request_text).to eq("recovered prompt")
      end

      it "applies the same <system-reminder> filtering to a recovered S3 body as an inline one" do
        fetched_body = {
          "messages" => [
            { "role" => "user", "content" => [ { "type" => "text", "text" => "<system-reminder>\nnoise\n</system-reminder>" }, { "type" => "text", "text" => "the real prompt" } ] }
          ]
        }
        allow(BedrockInvocationLogs::S3BodyFetcher).to receive(:call).and_return(fetched_body)

        message = message_with_s3_paths(input_s3_path: "s3://bucket/input.json")
        result = described_class.call(build_event(message: message), resolve_s3_bodies: true)

        expect(result.request_text).to eq("the real prompt")
      end

      it "resolves model_id/message_id/response_text from a fetched S3 output body" do
        fetched_body = JSON.parse([
          { type: "message_start", message: { model: "claude-sonnet-4-6", id: "msg_bdrk_from_s3" } },
          { type: "content_block_delta", index: 0, delta: { type: "text_delta", text: "recovered answer" } }
        ].to_json)
        allow(BedrockInvocationLogs::S3BodyFetcher).to receive(:call)
          .with("s3://bucket/output.json", region: nil).and_return(fetched_body)

        message = message_with_s3_paths(output_s3_path: "s3://bucket/output.json")
        result = described_class.call(build_event(message: message), resolve_s3_bodies: true)

        expect(result.model_id).to eq("claude-sonnet-4-6")
        expect(result.message_id).to eq("msg_bdrk_from_s3")
        expect(result.response_text).to eq("recovered answer")
      end

      it "falls back to a thinking + tool_use summary for an S3-resolved output body with no text_delta" do
        fetched_body = JSON.parse([
          { type: "content_block_start", index: 0, content_block: { type: "thinking", thinking: "", signature: "" } },
          { type: "content_block_delta", index: 0, delta: { type: "thinking_delta", thinking: "reasoning about the fix" } },
          { type: "content_block_stop", index: 0 },
          { type: "content_block_start", index: 1, content_block: { type: "tool_use", id: "toolu_1", name: "Bash", input: {} } },
          { type: "content_block_delta", index: 1, delta: { type: "input_json_delta", partial_json: "{\"command\": \"ls\"}" } },
          { type: "content_block_stop", index: 1 },
          { type: "message_stop" }
        ].to_json)
        allow(BedrockInvocationLogs::S3BodyFetcher).to receive(:call).and_return(fetched_body)

        message = message_with_s3_paths(output_s3_path: "s3://bucket/output.json")
        result = described_class.call(build_event(message: message), resolve_s3_bodies: true)

        expect(result.response_text).to eq(
          "[thinking] reasoning about the fix\n[tool_use: Bash] {\"command\": \"ls\"}"
        )
      end

      it "returns nil text (not a crash) when the injected fetcher can't resolve the body" do
        allow(BedrockInvocationLogs::S3BodyFetcher).to receive(:call).and_return(nil)

        message = message_with_s3_paths(input_s3_path: "s3://bucket/input.json")
        result = described_class.call(build_event(message: message), resolve_s3_bodies: true)

        expect(result.request_text).to be_nil
      end

      it "prefers the inline body over S3 resolution when both are somehow present" do
        expect(BedrockInvocationLogs::S3BodyFetcher).not_to receive(:call)

        message = message_with_s3_paths(
          input_s3_path: "s3://bucket/input.json",
          input_body_json: { messages: [ { role: "user", content: [ { type: "text", text: "inline prompt" } ] } ] }
        )
        result = described_class.call(build_event(message: message), resolve_s3_bodies: true)

        expect(result.request_text).to eq("inline prompt")
      end

      it "does not fetch S3 when no ...BodyS3Path key is present at all" do
        expect(BedrockInvocationLogs::S3BodyFetcher).not_to receive(:call)

        message = { requestId: "req-1", input: {} }.to_json
        result = described_class.call(build_event(message: message), resolve_s3_bodies: true)

        expect(result.request_text).to be_nil
      end
    end
  end
end
