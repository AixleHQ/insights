# frozen_string_literal: true

# Shared by the Aixle Flow partner ingest endpoints (/partner/v1/aixle_flow/{logs,metrics,traces}):
# connection auth and policy, the per-connection rate limit, and reading one OTLP/HTTP JSON
# request (gzip or plain) under byte caps. Contract: docs/integrations/aixle-flow-partner-contract.md
module AixleFlowPartnerIngest
  extend ActiveSupport::Concern

  MAX_COMPRESSED_BYTES = 5.megabytes
  MAX_DECOMPRESSED_BYTES = 50.megabytes
  CONNECTION_LIMIT_PER_MINUTE = 60
  READ_SLICE = 64.kilobytes

  class PayloadTooLarge < StandardError; end
  class InvalidPayload < StandardError; end

  # Seconds Flow waits before re-sending a chunk Insights could not take (503).
  UNAVAILABLE_RETRY_AFTER = 60

  included do
    include PartnerConnectionAuthentication

    before_action :authorize_ingest!
    before_action :check_connection_rate_limit!

    # Database, Redis or network unavailable: a clear 503 + Retry-After, so Flow re-sends
    # (INSIGHTS_RESEND=true) instead of reading a refusal. Other errors still answer 500,
    # which Flow re-sends too.
    rescue_from(*AixleFlow::TransientError.classes, with: :render_temporarily_unavailable)
  end

  private

  def render_temporarily_unavailable(error)
    Rails.logger.warn("[AixleFlow] event=ingest_unavailable connector_id=#{@connector&.id} error=#{error.class.name}")
    Rails.error.report(error, handled: true, context: { component: "aixle_flow", stage: "ingest_unavailable" })
    response.set_header("Retry-After", UNAVAILABLE_RETRY_AFTER.to_s)
    render json: { error: "temporarily_unavailable", retry_after: UNAVAILABLE_RETRY_AFTER },
           status: :service_unavailable
  end

  def authorize_ingest!
    authorize! @connector, to: :ingest?, with: Partner::AixleFlowConnectionPolicy
  end

  # One counter per connection for all three signals: Flow sends at most 50 requests
  # per connection per drain, the signals taking turns.
  def check_connection_rate_limit!
    window = Time.current.to_i / 60
    count = Rails.cache.increment("partner:logs_rate:#{@connector.id}:#{window}", 1, expires_in: 70.seconds)

    if count.nil?
      Rails.logger.warn("[AixleFlow] Redis unavailable for rate limit check — failing open")
      return
    end

    return if count <= CONNECTION_LIMIT_PER_MINUTE

    retry_after = 60 - (Time.current.to_i % 60)
    @connector.record_rejection!("rate_limited")
    response.set_header("Retry-After", retry_after.to_s)
    render json: { error: "rate_limited", retry_after: retry_after }, status: :too_many_requests
  end

  # The request's single resource entry under `envelope_key` (resourceLogs,
  # resourceMetrics or resourceSpans), with the Flow resource checks applied.
  # Returns [json, entry]. Raises PayloadTooLarge, InvalidPayload or
  # AixleFlow::LogsIngest::ChunkRejected.
  def read_otlp_request(envelope_key)
    json = parse_json(read_body)
    raise InvalidPayload, "body must be a JSON object" unless json.is_a?(Hash)

    entries = json[envelope_key]
    raise InvalidPayload, "#{envelope_key} missing" unless entries.is_a?(Array)
    raise InvalidPayload, "exactly one #{envelope_key} entry is required" unless entries.size == 1
    raise InvalidPayload, "#{envelope_key} entry must be an object" unless entries.first.is_a?(Hash)

    [ json, entries.first ]
  end

  # 413 tells Flow to halve the chunk and re-send it (contract), so every "too big" answer,
  # bytes or records, uses it.
  def reject_payload_too_large!(message = nil)
    @connector.record_rejection!("payload_too_large")
    body = { error: "payload_too_large" }
    body[:message] = message if message
    render json: body, status: 413
  end

  def reject_chunk!(reason)
    @connector.record_rejection!("chunk_rejected: #{reason}".truncate(200))
    render json: { error: "invalid_request", message: reason }, status: :unprocessable_content
  end

  # Reads the request body with a byte cap — never request.raw_post, which would
  # buffer an arbitrarily large body.
  def read_body
    raise PayloadTooLarge if request.content_length.to_i > MAX_COMPRESSED_BYTES

    body = read_capped(request.body, MAX_COMPRESSED_BYTES)
    @received_bytes = body.bytesize
    case request.headers["Content-Encoding"].to_s.strip.downcase
    when "gzip" then inflate_capped(body)
    when "", "identity" then body
    else raise InvalidPayload, "unsupported Content-Encoding"
    end
  end

  def read_capped(io, limit)
    io.rewind if io.respond_to?(:rewind)
    buffer = String.new(encoding: Encoding::BINARY)
    while (slice = io.read(READ_SLICE))
      buffer << slice
      raise PayloadTooLarge if buffer.bytesize > limit
    end
    buffer
  end

  # Streams the inflated bytes and aborts at the cap, so a decompression bomb
  # never grows memory past MAX_DECOMPRESSED_BYTES.
  def inflate_capped(data)
    reader = Zlib::GzipReader.new(StringIO.new(data))
    output = String.new(encoding: Encoding::BINARY)
    while (slice = reader.read(READ_SLICE))
      output << slice
      raise PayloadTooLarge if output.bytesize > MAX_DECOMPRESSED_BYTES
    end
    output
  rescue Zlib::Error
    raise InvalidPayload, "body is not valid gzip"
  ensure
    reader&.finish
  end

  def parse_json(body)
    raise InvalidPayload, "empty body" if body.blank?

    JSON.parse(body.force_encoding(Encoding::UTF_8))
  rescue JSON::ParserError, EncodingError
    raise InvalidPayload, "body is not valid JSON"
  end
end
