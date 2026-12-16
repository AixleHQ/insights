# frozen_string_literal: true

module OtelEvents
  UnsupportedToolError = Class.new(StandardError)

  class EventBuilder
    DETECTORS = %w[
      OtelEvents::CursorEventBuilder
      OtelEvents::CodexEventBuilder
      OtelEvents::GeminiCliEventBuilder
      OtelEvents::KiroEventBuilder
      OtelEvents::KiroHookEventBuilder
      OtelEvents::ClaudeCodeEventBuilder
      OtelEvents::GrokEventBuilder
      OtelEvents::AntigravityEventBuilder
    ].freeze

    OTEL_SERVICE_NAMES = [].freeze
    OTEL_EVENT_NAMES = [].freeze
    OTEL_EVENT_NAME_PREFIXES = [].freeze
    OTEL_PROVIDER_NAMES = [].freeze

    REJECTED_ATTRIBUTE_KEYS = [].freeze
    REJECTED_ATTRIBUTE_KEY_PREFIXES = [].freeze

    PROMPT_TEXT_KEYS = %w[prompt_text assistant_text].freeze

    PROVIDER_ATTRIBUTE_KEYS = %w[gen_ai.provider.name gen_ai.client.name].freeze

    ATTRIBUTION_RESOURCE_KEYS = %w[user_email email project_name].freeze

    def self.for(record: nil, resource_attributes: {})
      detect_builder_class(record: record, resource_attributes: resource_attributes)
        .new(resource_attributes: resource_attributes)
    end

    def self.detect_builder_class(record: nil, resource_attributes: {})
      service_name = (resource_attributes || {})["service.name"]
      attrs = flat_record_attributes(record)
      event_name = attrs["event.name"]
      provider_name = PROVIDER_ATTRIBUTE_KEYS.filter_map { |key| attrs[key] }.first

      detector_classes.find { |klass| klass.matches_otel_service_name?(service_name) } ||
        detector_classes.find { |klass| klass.matches_otel_event_name?(event_name) } ||
        detector_classes.find { |klass| klass.matches_otel_provider_name?(provider_name) } ||
        OtelEvents::GenericEventBuilder
    end

    def self.detector_classes
      DETECTORS.map(&:constantize)
    end

    def self.matches_otel_service_name?(service_name)
      service_name.present? && self::OTEL_SERVICE_NAMES.include?(service_name)
    end

    def self.matches_otel_event_name?(event_name)
      return false if event_name.blank?

      self::OTEL_EVENT_NAMES.include?(event_name) ||
        self::OTEL_EVENT_NAME_PREFIXES.any? { |prefix| event_name.start_with?(prefix) }
    end

    def self.matches_otel_provider_name?(provider_name)
      provider_name.present? && self::OTEL_PROVIDER_NAMES.include?(provider_name)
    end

    def self.flat_record_attributes(record)
      ((record || {})["attributes"] || []).each_with_object({}) do |attribute, memo|
        value = attribute["value"] || {}
        memo[attribute["key"]] = value["stringValue"] || value["intValue"] ||
                                  value["doubleValue"] || value["boolValue"]
      end
    end

    def initialize(resource_attributes: {})
      @resource_attributes = resource_attributes || {}
    end

    def call(record, organization:, user:, project_id:, repository_id: nil)
      attrs = attribute_hash(record)
      event_params = build_event_params(record, attrs, organization, user, project_id, repository_id)
      event_params[:metadata] = event_params[:metadata].except(*PROMPT_TEXT_KEYS) if event_params[:metadata]
      attribution = attribution_resource_attributes
      event_params[:metadata] = (event_params[:metadata] || {}).merge(attribution) if attribution.any?
      { event_params: event_params, attrs: attrs, raw_record: scrubbed_record(record) }
    end

    private

    attr_reader :resource_attributes

    def build_event_params(record, attrs, organization, user, project_id, repository_id)
      raise NotImplementedError, "#{self.class} must implement #build_event_params"
    end

    def attribution_resource_attributes
      resource_attributes.slice(*ATTRIBUTION_RESOURCE_KEYS).compact_blank
    end

    def rejected_attribute?(key)
      key = key.to_s
      self.class::REJECTED_ATTRIBUTE_KEYS.include?(key) ||
        key.start_with?(*self.class::REJECTED_ATTRIBUTE_KEY_PREFIXES)
    end

    def scrubbed_record(record)
      attributes = (record["attributes"] || []).reject { |attribute| rejected_attribute?(attribute["key"]) }
      record.merge("attributes" => attributes)
    end

    def attribute_hash(record)
      attrs = self.class.flat_record_attributes(record)
      attrs.reject! { |key, _| rejected_attribute?(key) }
      attrs["prompt_text"] = attrs.delete("prompt") if attrs.key?("prompt")
      attrs["assistant_text"] = attrs.delete("response") if attrs.key?("response")
      attrs
    end

    def otel_timestamp(nanos)
      return Time.current if nanos.blank? || nanos.to_i.zero?

      Time.at(nanos.to_i / 1_000_000_000.0)
    end
  end
end
