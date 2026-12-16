# frozen_string_literal: true

# KEEP IN SYNC: this file exists twice, byte for byte —
#   packages/api/lib/temporal/payload_encryption_codec.rb (Rails, starts workflows)
#   temporal/lib/temporal/payload_encryption_codec.rb      (worker, runs them)
# spec/lib/temporal/payload_encryption_codec_spec.rb fails when they differ.
#
# Encrypts every Temporal payload (workflow inputs, activity inputs and results,
# failure details) so workflow history and the Temporal UI hold no prompt or raw event
# text in the clear (FLOW-fix). Each payload is compressed (zlib, fast) and sealed with
# AES-256-GCM under a key derived from RAW_EVENT_ENCRYPTION_KEY, which the API and the
# worker already share for RawEventStore.
#
# Decoding always works and passes through any payload this codec did not produce, so
# workflows started before the codec was deployed keep running. ENCODING (sealing new
# payloads) is rolled out in two steps: this release ships with DEFAULT_ENABLED = false,
# so every process can decrypt before any process encrypts; the next release flips it to
# true. TEMPORAL_PAYLOAD_ENCRYPTION=true|false overrides the default per environment.
require "openssl"
require "zlib"
require "temporalio/api"
require "temporalio/converters/payload_codec"

module Temporal
  class PayloadEncryptionCodec < Temporalio::Converters::PayloadCodec
    ENCODING = "binary/aixle-encrypted"
    VERSION = "1"
    CIPHER = "aes-256-gcm"
    IV_LENGTH = 12
    TAG_LENGTH = 16
    KEY_CONTEXT = "temporal-payload-v1:"
    DEV_KEY = "default_dev_key_32_characters__"
    # Step 2 of the rollout: every process already decrypts (step 1), now encrypt.
    DEFAULT_ENABLED = true

    class DecryptionError < StandardError; end

    def self.enabled?
      value = ENV.fetch("TEMPORAL_PAYLOAD_ENCRYPTION", "").to_s.strip.downcase
      value.empty? ? DEFAULT_ENABLED : value == "true"
    end

    def self.default_key
      raw = ENV.fetch("RAW_EVENT_ENCRYPTION_KEY", "").to_s
      raw = DEV_KEY if raw.empty?
      OpenSSL::Digest::SHA256.digest("#{KEY_CONTEXT}#{raw}")
    end

    def initialize(key: self.class.default_key, encode: self.class.enabled?)
      super()
      @key = key
      @encode = encode
    end

    # Always returns an Array: the SDK passes a protobuf RepeatedField
    # (Payloads#payloads) and calls RepeatedField#replace with the result, which
    # raises TypeError for anything but an Array (FLOW-fix).
    def encode(payloads)
      return payloads.to_a unless @encode

      payloads.map { |payload| seal(payload) }
    end

    def decode(payloads)
      payloads.map { |payload| sealed?(payload) ? unseal(payload) : payload }
    end

    private

    def sealed?(payload)
      payload.metadata["encoding"] == ENCODING
    end

    def seal(payload)
      plain = Zlib::Deflate.deflate(Temporalio::Api::Common::V1::Payload.encode(payload), Zlib::BEST_SPEED)
      cipher = OpenSSL::Cipher.new(CIPHER).encrypt
      cipher.key = @key
      iv = cipher.random_iv
      sealed = cipher.update(plain) + cipher.final
      Temporalio::Api::Common::V1::Payload.new(
        metadata: { "encoding" => ENCODING, "encryption-version" => VERSION },
        data: iv + cipher.auth_tag + sealed
      )
    end

    def unseal(payload)
      data = payload.data
      raise DecryptionError, "encrypted payload too short" if data.bytesize < IV_LENGTH + TAG_LENGTH

      decipher = OpenSSL::Cipher.new(CIPHER).decrypt
      decipher.key = @key
      decipher.iv = data.byteslice(0, IV_LENGTH)
      decipher.auth_tag = data.byteslice(IV_LENGTH, TAG_LENGTH)
      plain = decipher.update(data.byteslice((IV_LENGTH + TAG_LENGTH)..)) + decipher.final
      Temporalio::Api::Common::V1::Payload.decode(Zlib::Inflate.inflate(plain))
    rescue OpenSSL::Cipher::CipherError, Zlib::Error
      # Never include the data: the message reaches logs and Rollbar.
      raise DecryptionError, "encrypted payload could not be decrypted (wrong key or corrupt data)"
    end
  end
end
