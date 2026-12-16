# frozen_string_literal: true

require "rails_helper"

RSpec.describe Webhooks::OpenrouterVerifier do
  let(:secret) { "s3cret" }
  let(:payload) { '{"a":1}' }
  # Independently computed: printf '{"a":1}' | openssl dgst -sha256 -hmac s3cret
  let(:digest) { OpenSSL::HMAC.hexdigest("SHA256", secret, payload) }

  it "computes a 64-char lowercase hex HMAC-SHA256" do
    expect(described_class.compute_signature(payload, secret)).to match(/\A\h{64}\z/).and eq(digest)
  end

  it "accepts bare hex, sha256= prefix and upper case" do
    [ digest, "sha256=#{digest}", digest.upcase ].each do |sig|
      expect(described_class.verify!(payload: payload, signature: sig, secret: secret)).to be true
    end
  end

  it "raises SignatureMissingError for nil/blank signature or secret" do
    [ nil, "", "  " ].each do |sig|
      expect { described_class.verify!(payload: payload, signature: sig, secret: secret) }
        .to raise_error(Webhooks::SignatureMissingError)
    end
    expect { described_class.verify!(payload: payload, signature: digest, secret: "") }
      .to raise_error(Webhooks::SignatureMissingError)
  end

  it "raises SignatureInvalidError on mismatch, wrong length or non-hex" do
    [ "0" * 64, "abc", "zz" * 32, "sha256=" ].each do |sig|
      expect { described_class.verify!(payload: payload, signature: sig, secret: secret) }
        .to raise_error(Webhooks::SignatureInvalidError)
    end
  end

  it "rejects a signature for a different body" do
    expect { described_class.verify!(payload: '{"a": 1}', signature: digest, secret: secret) }
      .to raise_error(Webhooks::SignatureInvalidError)
  end

  it "reads the header from the request" do
    request = instance_double(ActionDispatch::Request, headers: { "X-Openrouter-Signature" => digest })
    expect(described_class.extract_signature(request)).to eq(digest)
  end
end
