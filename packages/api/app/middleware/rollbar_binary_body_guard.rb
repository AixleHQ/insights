# frozen_string_literal: true

require "stringio"

# Neutralizes a binary (gzip / non-UTF-8) request body before rollbar-gem reads it.
#
# gzip endpoints (Otel, Ingest) send Content-Type: application/json with a gzip
# body. rollbar-gem's extractor matches "json", keeps the raw ASCII-8BIT bytes and
# JSON.dumps them (request_data_extractor.rb:50) — raising JSON::GeneratorError on
# 0x8B. That runs in build_data, before enforce_valid_utf8 and any config.transform,
# so a transform scrubber can't catch it; fires for both in-request Rollbar.* calls
# and uncaught exceptions (follow-up to AIX-858's binary-body work).
#
# Fix: inbound, stash the real bytes in RAW_POST_DATA (so request.raw_post still
# returns the real gzip for the controller) and swap rack.input for a safe
# placeholder, so every later reader — Rollbar included — sees safe bytes. Scoped to
# the exact requests the gem reads the body for (Content-Type contains "json"), so
# multipart / form uploads — which the gem never JSON-dumps — are left untouched.
class RollbarBinaryBodyGuard
  PLACEHOLDER = "[BINARY REQUEST BODY SCRUBBED]"
  RACK_INPUT = "rack.input"
  RAW_POST_DATA = "RAW_POST_DATA"
  # Mirrors rollbar-gem's RequestDataExtractor#json_request? — the only requests
  # whose raw body the gem reads and JSON.dumps.
  JSON_CONTENT_TYPE = /\bjson\b/

  def initialize(app)
    @app = app
  end

  def call(env)
    neutralize_binary_body(env)
    @app.call(env)
  end

  private

  # Only touches a json-content-type request with a binary body; everything else
  # (multipart uploads, form posts, normal UTF-8 JSON) is left completely untouched.
  def neutralize_binary_body(env)
    return unless env["CONTENT_TYPE"].to_s.match?(JSON_CONTENT_TYPE)

    input = env[RACK_INPUT]
    return unless input.respond_to?(:read) && input.respond_to?(:rewind)

    body = read_all(input)
    return if body.nil? || body.empty?
    return unless binary?(body)

    env[RAW_POST_DATA] = body
    env[RACK_INPUT] = StringIO.new(PLACEHOLDER)
  rescue StandardError => e
    Rails.logger.error("[RollbarBinaryBodyGuard] skipped: #{e.class}") # never break the request
  end

  # Binary = ASCII-8BIT with non-ASCII bytes, or any invalid-encoding string — both
  # make Rollbar's JSON.dump raise. Checked over the whole body, not a prefix sample.
  def binary?(body)
    if body.encoding == Encoding::ASCII_8BIT
      !body.ascii_only?
    else
      !body.valid_encoding?
    end
  end

  def read_all(input)
    input.rewind
    body = input.read
    input.rewind
    body
  end
end
