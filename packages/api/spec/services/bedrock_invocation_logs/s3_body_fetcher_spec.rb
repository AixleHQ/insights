# frozen_string_literal: true

require "rails_helper"

RSpec.describe BedrockInvocationLogs::S3BodyFetcher do
  let(:stubbed_client) { Aws::S3::Client.new(region: "us-east-1", stub_responses: true) }

  before do
    allow(Aws::S3::Client).to receive(:new).and_return(stubbed_client)
  end

  def gzip(string)
    io = StringIO.new
    writer = Zlib::GzipWriter.new(io)
    writer.write(string)
    writer.close
    io.string
  end

  describe ".call" do
    it "fetches and parses a plain (non-gzipped) JSON object" do
      json = { "messages" => [ { "role" => "user", "content" => [] } ] }.to_json
      stubbed_client.stub_responses(:get_object, body: json)

      result = described_class.call("s3://my-bucket/data/req-1_input.json", region: "us-east-1")

      expect(result).to eq({ "messages" => [ { "role" => "user", "content" => [] } ] })
    end

    it "fetches and gunzips a gzip-compressed JSON object" do
      json = { "messages" => [ { "role" => "user", "content" => [] } ] }.to_json
      stubbed_client.stub_responses(:get_object, body: gzip(json))

      result = described_class.call("s3://my-bucket/data/req-1_input.json.gz", region: "us-east-1")

      expect(result).to eq({ "messages" => [ { "role" => "user", "content" => [] } ] })
    end

    it "passes the parsed bucket/key to get_object" do
      stubbed_client.stub_responses(:get_object, body: "{}")

      expect(stubbed_client).to receive(:get_object)
        .with(bucket: "my-bucket", key: "data/req-1_input.json").and_call_original

      described_class.call("s3://my-bucket/data/req-1_input.json", region: "us-east-1")
    end

    it "returns nil for a malformed s3:// URI" do
      expect(described_class.call("not-an-s3-uri", region: "us-east-1")).to be_nil
    end

    it "returns nil for a nil s3 path" do
      expect(described_class.call(nil, region: "us-east-1")).to be_nil
    end

    it "returns nil when the object doesn't parse as JSON" do
      stubbed_client.stub_responses(:get_object, body: "not json {{{")

      result = described_class.call("s3://my-bucket/data/req-1_input.json", region: "us-east-1")

      expect(result).to be_nil
    end

    it "returns nil (not a crash) for a corrupt gzip-looking object" do
      stubbed_client.stub_responses(:get_object, body: "\x1f\x8bcorrupt-not-really-gzip".b)

      result = described_class.call("s3://my-bucket/data/req-1_input.json.gz", region: "us-east-1")

      expect(result).to be_nil
    end

    it "returns nil when the object is not found" do
      stubbed_client.stub_responses(:get_object, "NoSuchKey")

      result = described_class.call("s3://my-bucket/data/missing.json", region: "us-east-1")

      expect(result).to be_nil
    end

    it "returns nil on access denied" do
      stubbed_client.stub_responses(:get_object, "AccessDenied")

      result = described_class.call("s3://my-bucket/data/req-1_input.json", region: "us-east-1")

      expect(result).to be_nil
    end

    it "returns nil on other S3 service errors" do
      stubbed_client.stub_responses(:get_object, "ServiceUnavailable")

      result = described_class.call("s3://my-bucket/data/req-1_input.json", region: "us-east-1")

      expect(result).to be_nil
    end

    it "returns nil when the region is missing" do
      allow(Aws::S3::Client).to receive(:new).and_raise(Aws::Errors::MissingRegionError)

      result = described_class.call("s3://my-bucket/data/req-1_input.json")

      expect(result).to be_nil
    end

    it "returns nil when no AWS credentials are available" do
      allow(Aws::S3::Client).to receive(:new).and_raise(Aws::Errors::MissingCredentialsError)

      result = described_class.call("s3://my-bucket/data/req-1_input.json", region: "us-east-1")

      expect(result).to be_nil
    end

    it "returns nil on a networking error reaching AWS" do
      allow(Aws::S3::Client).to receive(:new)
        .and_raise(Seahorse::Client::NetworkingError.new(StandardError.new("connection timed out")))

      result = described_class.call("s3://my-bucket/data/req-1_input.json", region: "us-east-1")

      expect(result).to be_nil
    end
  end
end
