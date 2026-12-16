# frozen_string_literal: true

require "aws-sdk-s3"
require "securerandom"
require "openssl"

# Encrypted, long-retention store for raw invoice MIME (AIX-821).
#
# Deliberately separate from RawEventStore: that store holds ingest telemetry on a
# 3-day TTL and parses everything back as JSON. Financial source documents are
# different on both counts — they are opaque bytes (RFC 822 MIME, PDFs) that must
# survive verbatim, and they must be retained for years for audit/dispute, not
# expired in days. Same AES-256-GCM scheme and org-scoped key layout; different
# bucket, retention, and a byte-exact fetch instead of a JSON one.
class InvoiceRawStore
  BUCKET_NAME = "raw-invoices"
  ENCRYPTION_ALGORITHM = "aes-256-gcm"
  KEY_LENGTH = 32
  # Financial records retention: ~7 years. Overridable per environment, but never
  # the ingest 3-day TTL — deleting an invoice that early would destroy the audit trail.
  RETENTION_DAYS = 2555

  class << self
    def store(payload, organization_id:, metadata: {})
      key = generate_key(organization_id)
      bytes = payload.to_s.b
      encrypted, iv, auth_tag = encrypt(bytes)

      client.put_object(
        bucket: bucket_name,
        key: key,
        body: encrypted,
        metadata: {
          "organization-id" => organization_id.to_s,
          "iv" => Base64.strict_encode64(iv),
          "auth-tag" => Base64.strict_encode64(auth_tag),
          "created-at" => Time.current.iso8601
        }.merge(metadata.transform_keys(&:to_s))
      )

      key
    end

    # Returns the decrypted raw bytes verbatim (ASCII-8BIT), or nil if absent.
    def fetch_bytes(key)
      response = client.get_object(bucket: bucket_name, key: key)
      iv = Base64.strict_decode64(response.metadata["iv"])
      auth_tag = Base64.strict_decode64(response.metadata["auth-tag"])
      decrypt(response.body.read, iv, auth_tag)
    rescue Aws::S3::Errors::NoSuchKey
      nil
    end

    def delete(key)
      client.delete_object(bucket: bucket_name, key: key)
      true
    rescue Aws::S3::Errors::NoSuchKey
      false
    end

    def exists?(key)
      client.head_object(bucket: bucket_name, key: key)
      true
    rescue Aws::S3::Errors::NotFound
      false
    end

    # Idempotent, process-memoized bucket provisioning. The first inbound message in
    # a process verifies (and if needed creates) the bucket + lifecycle rule; every
    # subsequent message is a no-op with no S3 round-trip, so this is off the per-message
    # hot path. A failed check is NOT memoized, so a transient error retries next time.
    def ensure_bucket_exists!
      return true if @bucket_verified

      begin
        client.list_objects_v2(bucket: bucket_name, max_keys: 0)
      rescue Aws::S3::Errors::NoSuchBucket
        client.create_bucket(bucket: bucket_name)
        configure_lifecycle_policy!
      end

      @bucket_verified = true
    end

    private

    def client
      @client ||= Aws::S3::Client.new(s3_client_options)
    end

    def s3_client_options
      options = { region: region }
      if minio_mode?
        options[:endpoint] = endpoint_url
        options[:force_path_style] = true
        options[:access_key_id] = access_key_id
        options[:secret_access_key] = secret_access_key
      end
      options
    end

    def minio_mode?
      endpoint_url.present?
    end

    def endpoint_url
      ENV["MINIO_ENDPOINT"].presence || (Rails.env.local? ? "http://localhost:9000" : nil)
    end

    def region
      ENV.fetch("S3_REGION", ENV.fetch("MINIO_REGION", "us-east-1"))
    end

    def access_key_id
      ENV.fetch("MINIO_ACCESS_KEY", "minioadmin")
    end

    def secret_access_key
      ENV.fetch("MINIO_SECRET_KEY", "minioadmin")
    end

    def bucket_name
      ENV.fetch("RAW_INVOICES_BUCKET", BUCKET_NAME)
    end

    def retention_days
      ENV.fetch("RAW_INVOICES_RETENTION_DAYS", RETENTION_DAYS).to_i
    end

    def encryption_key
      @encryption_key ||= begin
        key = ENV.fetch("RAW_INVOICE_ENCRYPTION_KEY", nil).presence ||
              ENV.fetch("RAW_EVENT_ENCRYPTION_KEY", nil).presence
        if key.nil?
          # Fail closed in production: financial source documents are retained for
          # ~7 years, so silently encrypting them under a predictable in-repo dev key
          # (which is equivalent to no encryption) must never happen in prod.
          if Rails.env.production?
            raise "RAW_INVOICE_ENCRYPTION_KEY (or RAW_EVENT_ENCRYPTION_KEY) must be set in production"
          end

          Rails.logger.warn("[InvoiceRawStore] Using default encryption key - not suitable for production!")
          "default_dev_key_32_characters__"
        else
          key
        end
      end
    end

    def generate_key(organization_id)
      timestamp = Time.current.strftime("%Y/%m/%d/%H")
      "#{organization_id}/#{timestamp}/#{SecureRandom.uuid}.eml.enc"
    end

    def encrypt(plaintext)
      cipher = OpenSSL::Cipher.new(ENCRYPTION_ALGORITHM)
      cipher.encrypt
      cipher.key = encryption_key.byteslice(0, KEY_LENGTH).ljust(KEY_LENGTH, "\0")
      iv = cipher.random_iv
      cipher.auth_data = ""
      encrypted = cipher.update(plaintext) + cipher.final
      [ encrypted, iv, cipher.auth_tag ]
    end

    def decrypt(ciphertext, iv, auth_tag)
      decipher = OpenSSL::Cipher.new(ENCRYPTION_ALGORITHM)
      decipher.decrypt
      decipher.key = encryption_key.byteslice(0, KEY_LENGTH).ljust(KEY_LENGTH, "\0")
      decipher.iv = iv
      decipher.auth_tag = auth_tag
      decipher.auth_data = ""
      decipher.update(ciphertext) + decipher.final
    end

    def configure_lifecycle_policy!
      client.put_bucket_lifecycle_configuration(
        bucket: bucket_name,
        lifecycle_configuration: {
          rules: [
            {
              id: "expire-raw-invoices",
              status: "Enabled",
              filter: { prefix: "" },
              expiration: { days: retention_days }
            }
          ]
        }
      )
    end
  end
end
