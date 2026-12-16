# frozen_string_literal: true

require "rails_helper"
require "stringio"

RSpec.describe RollbarBinaryBodyGuard do
  # Echoes back what the controller sees, so assertions can prove the real body
  # still reaches the app untouched.
  let(:app) do
    lambda do |env|
      req = ActionDispatch::Request.new(env)
      [ 200, { "Content-Type" => "text/plain" }, [ req.raw_post ] ]
    end
  end
  let(:middleware) { described_class.new(app) }

  def env_for(body, content_type: "application/json")
    env = Rack::MockRequest.env_for("/api/v1/otel/logs", method: "POST", input: body)
    env["CONTENT_TYPE"] = content_type
    env
  end

  # 0x1F 0x8B: gzip magic — the exact shape that reaches Rollbar from an OTLP/ingest body.
  let(:gzip_body) { ActiveSupport::Gzip.compress('{"resourceLogs":[]}') }

  describe "#call with a binary (gzip) body" do
    it "swaps rack.input for a UTF-8-safe placeholder" do
      env = env_for(gzip_body)

      middleware.call(env)

      expect(env["rack.input"].read).to eq(described_class::PLACEHOLDER)
    end

    it "preserves the real body for the controller via RAW_POST_DATA" do
      env = env_for(gzip_body)

      _status, _headers, body = middleware.call(env)

      expect(body.first.b).to eq(gzip_body.b)
      expect(ActiveSupport::Gzip.decompress(body.first)).to eq('{"resourceLogs":[]}')
    end

    it "leaves a payload Rollbar's extractor can serialize without raising" do
      env = env_for(gzip_body)

      middleware.call(env)

      extractor = Object.new.extend(Rollbar::RequestDataExtractor)
      data = extractor.extract_request_data_from_rack(env)
      expect { JSON.generate(data) }.not_to raise_error
    end
  end

  describe "#call with a normal UTF-8 body" do
    it "does not touch rack.input" do
      env = env_for('{"hello":"world"}')
      original_input = env["rack.input"]

      middleware.call(env)

      expect(env["rack.input"]).to equal(original_input)
      expect(env["rack.input"].read).to eq('{"hello":"world"}')
    end

    it "passes the body through unchanged to the app" do
      env = env_for('{"hello":"world"}')

      _status, _headers, body = middleware.call(env)

      expect(body.first).to eq('{"hello":"world"}')
    end
  end

  describe "#call with a non-JSON content type (the gem never JSON-dumps it)" do
    it "leaves a binary body untouched for a multipart upload" do
      png = "\x89PNG\r\n\x1A\n".b + "rest-of-image".b
      body = "--boundary\r\nContent-Disposition: form-data; name=\"file\"; " \
             "filename=\"a.png\"\r\nContent-Type: image/png\r\n\r\n".b + png + "\r\n--boundary--\r\n".b
      env = env_for(body, content_type: "multipart/form-data; boundary=boundary")
      original_input = env["rack.input"]

      middleware.call(env)

      expect(env["rack.input"]).to equal(original_input)
      expect(env["rack.input"].read).to eq(body)
    end

    it "leaves a protobuf binary body untouched" do
      env = env_for(gzip_body, content_type: "application/x-protobuf")
      original_input = env["rack.input"]

      middleware.call(env)

      expect(env["rack.input"]).to equal(original_input)
    end
  end

  describe "edge cases — never raises, never corrupts" do
    it "leaves an empty body untouched" do
      env = env_for("")
      original_input = env["rack.input"]

      middleware.call(env)

      expect(env["rack.input"]).to equal(original_input)
    end

    it "ignores an env without a readable rack.input" do
      env = { "rack.input" => nil }

      expect { described_class.new(->(_e) { [ 200, {}, [] ] }).call(env) }.not_to raise_error
    end

    it "does not blow up and still calls the app when sampling fails" do
      broken = Object.new
      def broken.read(*) = raise("boom")
      def broken.rewind = nil
      env = { "rack.input" => broken }
      called = false
      app = ->(_e) { called = true; [ 200, {}, [] ] }

      expect { described_class.new(app).call(env) }.not_to raise_error
      expect(called).to be(true)
    end

    it "treats an invalid-UTF-8 body (not gzip) as binary too" do
      env = env_for("ok".b + "\xFF".b)

      middleware.call(env)

      expect(env["rack.input"].read).to eq(described_class::PLACEHOLDER)
    end
  end

  describe "middleware stack ordering" do
    it "sits directly after Rollbar's middleware so it runs before controllers but inside Rollbar" do
      stack = Rails.application.middleware.map(&:klass)
      rollbar_index = stack.index(Rollbar::Middleware::Rails::RollbarMiddleware)
      guard_index = stack.index(RollbarBinaryBodyGuard)

      expect(rollbar_index).not_to be_nil
      expect(guard_index).not_to be_nil
      expect(guard_index).to eq(rollbar_index + 1)
    end
  end
end
