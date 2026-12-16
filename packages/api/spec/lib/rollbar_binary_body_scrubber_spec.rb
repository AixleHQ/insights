# frozen_string_literal: true

require "rails_helper"

# AIX-858. Runs from Rollbar's transform loop, which swallows + logs a raise and
# BREAKS out of the handler list — so a raise would leave the binary payload and trip
# the failsafe. "does not raise" is a correctness assertion here, not hygiene.
RSpec.describe RollbarBinaryBodyScrubber do
  # 0x1F 0x8B: gzip magic — the shape that reaches us from a gzip OTLP/ingest body.
  let(:gzip_bytes) { "\x1F\x8B\x08\x00binarygarbage".b }
  let(:placeholder) { described_class::PLACEHOLDER }

  def payload_with(body)
    { payload: { "data" => { request: { body: body, url: "https://x.test/api/v1/otel/logs" } } } }
  end

  describe ".call" do
    it "replaces a binary (ASCII-8BIT) body with the placeholder" do
      options = payload_with(gzip_bytes)

      described_class.call(options)

      expect(options[:payload]["data"][:request][:body]).to eq(placeholder)
    end

    it "leaves the resulting payload JSON-serializable" do
      options = payload_with(gzip_bytes)

      described_class.call(options)

      expect { JSON.generate(options[:payload]) }.not_to raise_error
    end

    it "scrubs binary strings nested in arrays" do
      options = { payload: { "data" => { request: { "body.multi" => [ "ok", gzip_bytes ] } } } }

      described_class.call(options)

      expect(options[:payload]["data"][:request]["body.multi"]).to eq([ "ok", placeholder ])
    end

    it "scrubs an invalid-UTF-8 string even when the encoding claims UTF-8" do
      invalid = "valid\xFF".dup.force_encoding("UTF-8")
      options = payload_with(invalid)

      described_class.call(options)

      expect(options[:payload]["data"][:request][:body]).to eq(placeholder)
    end

    it "leaves ordinary UTF-8 strings untouched" do
      options = payload_with("perfectly fine UTF-8 — body")

      described_class.call(options)

      expect(options[:payload]["data"][:request][:body]).to eq("perfectly fine UTF-8 — body")
    end

    it "leaves a pure-ASCII binary-encoded string untouched (nothing to scrub)" do
      ascii = "GET /ok".b
      options = payload_with(ascii)

      described_class.call(options)

      expect(options[:payload]["data"][:request][:body]).to eq("GET /ok")
    end

    # Each of these would raise from a naive implementation; a raise ships the
    # binary payload and trips the failsafe, so every one is a correctness case.
    [
      [ "an empty options hash", {} ],
      [ "a nil payload", { payload: nil } ],
      [ "a payload that is not a Hash", { payload: "boom" } ],
      [ "a nil data node", { payload: { "data" => nil } } ]
    ].each do |description, options|
      it "does not raise on #{description}" do
        expect { described_class.call(options) }.not_to raise_error
      end
    end

    it "does not raise when handed no options hash at all" do
      expect { described_class.call(nil) }.not_to raise_error
    end
  end
end
