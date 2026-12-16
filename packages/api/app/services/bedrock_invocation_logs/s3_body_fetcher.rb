# frozen_string_literal: true

require "aws-sdk-s3"
require "zlib"
require "stringio"

module BedrockInvocationLogs
  class S3BodyFetcher
    GZIP_MAGIC_BYTES = [ 0x1f, 0x8b ].freeze
    S3_URI_PATTERN = %r{\As3://(?<bucket>[^/]+)/(?<key>.+)\z}

    def self.call(s3_uri, region: nil)
      new(s3_uri, region: region).call
    end

    def initialize(s3_uri, region: nil)
      @s3_uri = s3_uri
      @region = region
    end

    def call
      match = S3_URI_PATTERN.match(@s3_uri.to_s)
      return log_and_skip("not a valid s3:// URI: #{@s3_uri.inspect}") unless match

      raw = fetch_object(match[:bucket], match[:key])
      return nil if raw.nil?

      text = decompress(raw)
      return nil if text.nil?

      JSON.parse(text)
    rescue JSON::ParserError => e
      log_and_skip("offloaded body at #{@s3_uri} did not parse as JSON: #{e.message}")
    end

    private

    def fetch_object(bucket, key)
      client.get_object(bucket: bucket, key: key).body.read
    rescue Aws::S3::Errors::NoSuchKey
      log_and_skip("no such S3 object: s3://#{bucket}/#{key}")
    rescue Aws::S3::Errors::ServiceError => e
      log_and_skip("S3 error fetching s3://#{bucket}/#{key}: #{e.message}")
    rescue Aws::Errors::MissingRegionError
      log_and_skip("region is required to fetch an offloaded S3 body")
    rescue Aws::Errors::MissingCredentialsError
      log_and_skip("no AWS credentials available — the ECS task role is not attached or not assumable in this environment")
    rescue Seahorse::Client::NetworkingError => e
      log_and_skip("network error fetching s3://#{bucket}/#{key}: #{e.message}")
    end

    def decompress(raw)
      return raw unless gzip?(raw)

      Zlib::GzipReader.new(StringIO.new(raw)).read
    rescue Zlib::GzipFile::Error => e
      log_and_skip("failed to gunzip offloaded S3 body at #{@s3_uri}: #{e.message}")
    end

    def gzip?(raw)
      raw.getbyte(0) == GZIP_MAGIC_BYTES[0] && raw.getbyte(1) == GZIP_MAGIC_BYTES[1]
    end

    def client
      @client ||= Aws::S3::Client.new(region: @region)
    end

    def log_and_skip(message)
      Rails.logger.warn("[BedrockInvocationLogs::S3BodyFetcher] #{message}")
      nil
    end
  end
end
