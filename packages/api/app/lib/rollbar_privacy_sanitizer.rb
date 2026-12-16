# frozen_string_literal: true

# Fail-closed egress filtering for Rollbar data that field-name scrubbers cannot
# safely cover. The payload is mutated in place because Rollbar ignores transform
# return values.
module RollbarPrivacySanitizer
  PLACEHOLDER = "[FILTERED]"

  class << self
    def call(options)
      payloads = nodes(options, :payload)
      payloads.each do |payload|
        nodes(payload, :data).each { |data| sanitize_data(data) }
      end
      nil
    rescue StandardError => e
      payloads&.each { |payload| replace_with_safe_payload(payload) }
      log_failure(e)
      nil
    end

    private

    def sanitize_data(data)
      return unless data.is_a?(Hash)

      remove(data, :person)
      nodes(data, :body).each { |body| filter_exception_messages(body) }
      nodes(data, :request).each { |request| filter_sidekiq_args(request) }
    end

    def filter_exception_messages(body)
      return unless body.is_a?(Hash)

      nodes(body, :trace).each { |trace| filter_trace(trace) }
      nodes(body, :trace_chain).each do |trace_chain|
        trace_chain.each { |trace| filter_trace(trace) } if trace_chain.is_a?(Array)
      end
    end

    def filter_trace(trace)
      return unless trace.is_a?(Hash)

      nodes(trace, :exception).each do |exception|
        next unless exception.is_a?(Hash)

        replace(exception, :message)
        replace(exception, :description)
      end
    end

    def filter_sidekiq_args(request)
      return unless request.is_a?(Hash)

      nodes(request, :params).each do |params|
        next unless params.is_a?(Hash)

        nodes(params, :args).each do |args|
          args.fill(PLACEHOLDER) if args.is_a?(Array)
        end
      end
    end

    def nodes(hash, key)
      return [] unless hash.is_a?(Hash)

      values = []
      values << hash[key] if hash.key?(key)
      values << hash[key.to_s] if hash.key?(key.to_s)

      values.uniq(&:object_id)
    end

    def replace(hash, key)
      hash[key] = PLACEHOLDER if hash.key?(key)
      hash[key.to_s] = PLACEHOLDER if hash.key?(key.to_s)
    end

    def remove(hash, key)
      hash.delete(key)
      hash.delete(key.to_s)
    end

    def replace_with_safe_payload(payload)
      return unless payload.is_a?(Hash)

      safe_payload = {
        "data" => {
          environment: "unspecified",
          level: "error",
          language: "ruby",
          framework: "Rails",
          body: { message: { body: PLACEHOLDER } }
        }
      }
      Hash.instance_method(:replace).bind_call(payload, safe_payload)
    rescue StandardError
      nil
    end

    def log_failure(error)
      Rails.logger.error("[AIX-714] Rollbar privacy sanitizer failed: #{error.class}")
    rescue StandardError
      nil
    end
  end
end
