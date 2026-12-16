# frozen_string_literal: true

module AixleFlow
  # Flattens an OTLP/HTTP JSON attribute list ([{ "key" => k, "value" => AnyValue }])
  # into a plain Hash. Proto JSON writes int64 as a string, so `intValue` may be
  # "123"; it is returned as an Integer when it parses as one, otherwise as given
  # (the mapper then rejects the record). Structured values (semconv v0.1.0 writes
  # e.g. gen_ai.response.finish_reasons as an arrayValue) unwrap to an Array / Hash
  # (FLOW-358); ContentFilter still never stores a non-scalar value.
  module OtlpAttributes
    module_function

    def to_h(list)
      return {} unless list.is_a?(Array)

      list.each_with_object({}) do |entry, out|
        next unless entry.is_a?(Hash) && entry["key"].is_a?(String)

        out[entry["key"]] = unwrap(entry["value"])
      end
    end

    def unwrap(value)
      return nil unless value.is_a?(Hash)

      if value.key?("stringValue")
        value["stringValue"]
      elsif value.key?("intValue")
        integer_or_raw(value["intValue"])
      elsif value.key?("doubleValue")
        value["doubleValue"]
      elsif value.key?("boolValue")
        value["boolValue"]
      elsif value.key?("arrayValue")
        Array(value.dig("arrayValue", "values")).map { |item| unwrap(item) }
      elsif value.key?("kvlistValue")
        to_h(value.dig("kvlistValue", "values"))
      end
    end

    def integer_or_raw(raw)
      return raw if raw.is_a?(Integer)
      return Integer(raw, 10) if raw.is_a?(String) && raw.match?(/\A-?\d+\z/)

      raw
    end
  end
end
