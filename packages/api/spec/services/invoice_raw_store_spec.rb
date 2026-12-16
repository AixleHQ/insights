require "rails_helper"

RSpec.describe InvoiceRawStore do
  let(:organization_id) { SecureRandom.uuid }
  let(:mime) { "From: billing@anthropic.com\r\nSubject: Invoice\r\n\r\n%PDF-1.4 binary\x00\xFF body" }
  let(:s3_client) { instance_double(Aws::S3::Client) }

  before do
    allow(Aws::S3::Client).to receive(:new).and_return(s3_client)
    described_class.instance_variable_set(:@client, nil)
    described_class.instance_variable_set(:@encryption_key, nil)
    described_class.instance_variable_set(:@bucket_verified, nil)
  end

  describe ".store" do
    it "stores encrypted raw MIME into the dedicated invoices bucket" do
      allow(s3_client).to receive(:put_object)

      key = described_class.store(mime, organization_id: organization_id, metadata: { "message-id" => "<a@b>" })

      expect(key).to start_with("#{organization_id}/")
      expect(key).to end_with(".eml.enc")
      expect(s3_client).to have_received(:put_object) do |args|
        expect(args[:bucket]).to eq("raw-invoices")
        expect(args[:key]).to eq(key)
        expect(args[:body]).to be_a(String)
        expect(args[:body]).not_to include("%PDF-1.4") # encrypted at rest
        expect(args[:metadata]["organization-id"]).to eq(organization_id)
        expect(args[:metadata]["message-id"]).to eq("<a@b>")
        expect(args[:metadata]["iv"]).to be_present
        expect(args[:metadata]["auth-tag"]).to be_present
      end
    end
  end

  describe ".fetch_bytes" do
    it "roundtrips the exact raw bytes (no JSON parsing)" do
      stored_body = nil
      stored_meta = nil
      allow(s3_client).to receive(:put_object) do |args|
        stored_body = args[:body]
        stored_meta = args[:metadata]
      end

      key = described_class.store(mime, organization_id: organization_id)

      response = double("S3Response", body: StringIO.new(stored_body), metadata: stored_meta)
      allow(s3_client).to receive(:get_object).and_return(response)

      expect(described_class.fetch_bytes(key)).to eq(mime.b)
    end

    it "returns nil when the key is missing" do
      allow(s3_client).to receive(:get_object).and_raise(Aws::S3::Errors::NoSuchKey.new(nil, "nope"))
      expect(described_class.fetch_bytes("missing.eml.enc")).to be_nil
    end
  end

  describe "encryption key" do
    it "fails closed in production when no key is configured" do
      allow(Rails).to receive(:env).and_return(ActiveSupport::StringInquirer.new("production"))
      allow(ENV).to receive(:fetch).and_call_original
      allow(ENV).to receive(:fetch).with("RAW_INVOICE_ENCRYPTION_KEY", nil).and_return(nil)
      allow(ENV).to receive(:fetch).with("RAW_EVENT_ENCRYPTION_KEY", nil).and_return(nil)
      allow(s3_client).to receive(:put_object)

      expect { described_class.store(mime, organization_id: organization_id) }
        .to raise_error(/must be set in production/)
    end

    it "falls back to the dev key outside production" do
      allow(ENV).to receive(:fetch).and_call_original
      allow(ENV).to receive(:fetch).with("RAW_INVOICE_ENCRYPTION_KEY", nil).and_return(nil)
      allow(ENV).to receive(:fetch).with("RAW_EVENT_ENCRYPTION_KEY", nil).and_return(nil)
      allow(s3_client).to receive(:put_object)

      expect { described_class.store(mime, organization_id: organization_id) }.not_to raise_error
    end
  end

  describe ".ensure_bucket_exists!" do
    it "creates the invoices bucket with a long financial retention" do
      allow(s3_client).to receive(:list_objects_v2).and_raise(Aws::S3::Errors::NoSuchBucket.new(nil, "no bucket"))
      allow(s3_client).to receive(:create_bucket)
      allow(s3_client).to receive(:put_bucket_lifecycle_configuration)

      described_class.ensure_bucket_exists!

      expect(s3_client).to have_received(:create_bucket).with(bucket: "raw-invoices")
      expect(s3_client).to have_received(:put_bucket_lifecycle_configuration) do |args|
        rule = args[:lifecycle_configuration][:rules].first
        expect(rule[:expiration][:days]).to be >= 2555 # ~7 years, not the 3-day ingest TTL
      end
    end

    it "verifies the bucket only once per process (off the per-message hot path)" do
      allow(s3_client).to receive(:list_objects_v2)

      3.times { described_class.ensure_bucket_exists! }

      expect(s3_client).to have_received(:list_objects_v2).once
    end
  end
end
