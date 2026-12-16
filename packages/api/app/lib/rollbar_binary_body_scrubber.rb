# frozen_string_literal: true

# Defense-in-depth: replaces non-UTF-8 (binary) strings anywhere in a Rollbar
# payload with a placeholder so JSON serialization can't fail.
#
# Does NOT catch the gzip request-body crash (that's in build_data before any
# transform — handled by the RollbarBinaryBodyGuard middleware). This is a backstop
# for binary bytes reaching the payload via other paths (extra/custom data, locals).
#
# Must never raise: Rollbar's transform loop rescues a raise and BREAKS out of the
# handler list (rollbar-3.7.0 item.rb:295-307), leaving the binary in place.
module RollbarBinaryBodyScrubber
  PLACEHOLDER = "[BINARY CONTENT SCRUBBED]"

  # Bound recursion on pathologically nested payloads.
  MAX_DEPTH = 20

  class << self
    # Rollbar passes its transform options hash; the payload is mutated in place.
    def call(options)
      payload = options.is_a?(Hash) ? options[:payload] : nil
      scrub(payload, 0)
      nil
    rescue StandardError => e
      # Swallow (see header) — log only the class, never the binary/sensitive value.
      Rails.logger.error("[AIX-858] Rollbar binary-body scrubber failed: #{e.class}")
      nil
    end

    private

    def scrub(node, depth)
      return if depth > MAX_DEPTH

      case node
      when Hash
        node.each { |key, value| node[key] = scrub_value(value, depth) }
      when Array
        node.each_index { |i| node[i] = scrub_value(node[i], depth) }
      end
    end

    def scrub_value(value, depth)
      case value
      when String
        binary?(value) ? PLACEHOLDER : value
      when Hash, Array
        scrub(value, depth + 1)
        value
      else
        value
      end
    end

    # Binary = ASCII-8BIT with non-ASCII bytes, or any invalid-encoding string;
    # both make JSON.generate raise. Valid UTF-8 passes through untouched.
    def binary?(string)
      encoding = string.encoding
      return true if encoding == Encoding::ASCII_8BIT && !string.ascii_only?

      !string.valid_encoding?
    end
  end
end
