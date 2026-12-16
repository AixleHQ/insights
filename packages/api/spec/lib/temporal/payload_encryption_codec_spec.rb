# frozen_string_literal: true

require "rails_helper"

RSpec.describe Temporal::PayloadEncryptionCodec do
  let(:key) { OpenSSL::Digest::SHA256.digest("test-key") }
  let(:codec) { described_class.new(key: key, encode: true) }
  let(:prompt) { "deploy with AKIAIOSFODNN7EXAMPLE and #{'context ' * 500}" }
  let(:payload) do
    Temporalio::Api::Common::V1::Payload.new(metadata: { "encoding" => "json/plain" }, data: { raw_payload: prompt }.to_json)
  end

  it "round-trips a payload and hides its content" do
    sealed = codec.encode([ payload ]).first

    expect(sealed.metadata["encoding"]).to eq("binary/aixle-encrypted")
    expect(sealed.data).not_to include("AKIAIOSFODNN7EXAMPLE")
    expect(sealed.data).not_to include("raw_payload")
    expect(codec.decode([ sealed ]).first).to eq(payload)
  end

  it "compresses before sealing" do
    expect(codec.encode([ payload ]).first.data.bytesize).to be < payload.data.bytesize / 2
  end

  it "uses a fresh IV per payload" do
    first, second = codec.encode([ payload, payload ])

    expect(first.data).not_to eq(second.data)
  end

  it "passes through payloads it did not produce (workflows started before the codec)" do
    expect(codec.decode([ payload ]).first).to equal(payload)
  end

  it "does not encode when disabled, and still decodes" do
    sealed = codec.encode([ payload ]).first
    off = described_class.new(key: key, encode: false)

    expect(off.encode([ payload ]).first).to equal(payload)
    expect(off.decode([ sealed ]).first).to eq(payload)
  end

  it "refuses another key without quoting the data" do
    sealed = codec.encode([ payload ]).first
    other = described_class.new(key: OpenSSL::Digest::SHA256.digest("other"), encode: true)

    expect { other.decode([ sealed ]) }.to raise_error(described_class::DecryptionError) do |error|
      expect(error.message).not_to include("AKIA")
    end
  end

  it "derives its key from RAW_EVENT_ENCRYPTION_KEY, separate from RawEventStore's" do
    stub_const("ENV", ENV.to_hash.merge("RAW_EVENT_ENCRYPTION_KEY" => "k" * 32))

    expect(described_class.default_key.bytesize).to eq(32)
    expect(described_class.default_key).not_to eq("k" * 32)
  end

  it "follows DEFAULT_ENABLED unless TEMPORAL_PAYLOAD_ENCRYPTION says true or false" do
    stub_const("ENV", ENV.to_hash.except("TEMPORAL_PAYLOAD_ENCRYPTION"))
    expect(described_class.enabled?).to be(described_class::DEFAULT_ENABLED)
    stub_const("ENV", ENV.to_hash.merge("TEMPORAL_PAYLOAD_ENCRYPTION" => "true"))
    expect(described_class.enabled?).to be(true)
    stub_const("ENV", ENV.to_hash.merge("TEMPORAL_PAYLOAD_ENCRYPTION" => "false"))
    expect(described_class.enabled?).to be(false)
  end

  # Rollout step 2: encryption on once every process decrypts (step 1, released before).
  it "encrypts by default" do
    expect(described_class::DEFAULT_ENABLED).to be(true)
  end

  it "is the same file as the worker's copy" do
    api = Rails.root.join("lib/temporal/payload_encryption_codec.rb").read
    worker = Rails.root.join("../../temporal/lib/temporal/payload_encryption_codec.rb").read

    expect(worker).to eq(api)
  end

  # The temporalio SDK raises ArgumentError in Worker.new when the client has a payload
  # codec and the worker has no codec thread pool, so the worker never starts and ECS keeps
  # the old task. This spec suite cannot boot the worker (its own image and gems), so it
  # checks the source.
  it "gives the worker a payload codec thread pool" do
    worker = Rails.root.join("../../temporal/workers/ingestion_worker.rb").read

    expect(worker).to include("payload_codec: Temporal::PayloadEncryptionCodec.new")
    expect(worker).to match(/workflow_payload_codec_thread_pool: Temporalio::Worker::ThreadPool\.default/)
  end

  describe "Temporal::Client data converter" do
    let(:converter) { Temporal::Client.send(:data_converter) }

    context "with encryption on" do
      before { stub_const("ENV", ENV.to_hash.merge("TEMPORAL_PAYLOAD_ENCRYPTION" => "true")) }

      it "encrypts workflow arguments end to end and moves failure messages into payloads" do
        payloads = converter.to_payloads([ { "raw_payload" => prompt } ])

        expect(payloads.payloads.first.metadata["encoding"]).to eq("binary/aixle-encrypted")
        expect(payloads.payloads.first.data).not_to include("AKIA")
        expect(converter.from_payloads(payloads)).to eq([ { "raw_payload" => prompt } ])
        expect(converter.failure_converter.encode_common_attributes).to be(true)
      end
    end

    # The SDK hands the codec a protobuf RepeatedField and replaces it with the result
    # (DataConverter#to_payloads). Returning the RepeatedField itself raised TypeError and
    # failed every workflow start with arguments while encryption was off (FLOW-fix).
    context "with encryption off" do
      before { stub_const("ENV", ENV.to_hash.merge("TEMPORAL_PAYLOAD_ENCRYPTION" => "false")) }

      it "converts workflow arguments without encrypting them" do
        payloads = converter.to_payloads([ { "raw_payload" => prompt }, "second" ])

        expect(payloads.payloads.map { |p| p.metadata["encoding"] }).to all(eq("json/plain"))
        expect(converter.from_payloads(payloads)).to eq([ { "raw_payload" => prompt }, "second" ])
        expect(converter.failure_converter.encode_common_attributes).to be(false)
      end
    end
  end
end
