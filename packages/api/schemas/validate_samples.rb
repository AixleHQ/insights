#!/usr/bin/env ruby
# frozen_string_literal: true

# Standalone validator for the canonical event schema (event.v2.schema.json).
# No external gems: uses only the Ruby stdlib so it runs anywhere Ruby is present.
# Checks the invariants the contract depends on: required keys, enum membership,
# JSON types, and additionalProperties:false at the root and inside metadata.
#
# Usage:
#   ruby packages/api/schemas/validate_samples.rb
# Exit code 0 = all samples valid, 1 = at least one violation.

require "json"

SCHEMA_PATH = File.expand_path("event.v2.schema.json", __dir__)
SAMPLES_DIR = File.expand_path("samples", __dir__)

schema = JSON.parse(File.read(SCHEMA_PATH))

def json_type_ok?(value, type)
  types = Array(type)
  types.any? do |t|
    case t
    when "string" then value.is_a?(String)
    when "integer" then value.is_a?(Integer)
    when "number" then value.is_a?(Numeric)
    when "boolean" then [ true, false ].include?(value)
    when "array" then value.is_a?(Array)
    when "object" then value.is_a?(Hash)
    when "null" then value.nil?
    else false
    end
  end
end

def validate(object, schema, path, errors)
  required = schema["required"] || []
  required.each do |key|
    errors << "#{path}: missing required key '#{key}'" unless object.key?(key)
  end

  props = schema["properties"] || {}
  if schema["additionalProperties"] == false
    object.each_key do |key|
      errors << "#{path}: unexpected key '#{key}' (additionalProperties: false)" unless props.key?(key)
    end
  end

  object.each do |key, value|
    spec = props[key]
    next unless spec

    if spec["type"] && !json_type_ok?(value, spec["type"])
      errors << "#{path}.#{key}: type mismatch, expected #{Array(spec['type']).join('|')}, got #{value.class}"
    end

    if spec["enum"] && !value.nil? && !spec["enum"].include?(value)
      errors << "#{path}.#{key}: '#{value}' not in enum #{spec['enum'].join(', ')}"
    end

    if spec["minimum"] && value.is_a?(Numeric) && value < spec["minimum"]
      errors << "#{path}.#{key}: #{value} below minimum #{spec['minimum']}"
    end

    if spec["pattern"] && value.is_a?(String) && !Regexp.new(spec["pattern"]).match?(value)
      errors << "#{path}.#{key}: '#{value}' does not match pattern #{spec['pattern']}"
    end

    if spec["type"] == "object" && value.is_a?(Hash)
      validate(value, spec, "#{path}.#{key}", errors)
    end

    if spec["items"] && value.is_a?(Array)
      value.each_with_index do |item, i|
        unless json_type_ok?(item, spec["items"]["type"])
          errors << "#{path}.#{key}[#{i}]: type mismatch, expected #{spec['items']['type']}"
        end
      end
    end
  end
end

samples = Dir.glob(File.join(SAMPLES_DIR, "*.json")).sort
if samples.empty?
  warn "No sample payloads found in #{SAMPLES_DIR}"
  exit 1
end

total_errors = 0
samples.each do |file|
  object = JSON.parse(File.read(file))
  errors = []
  validate(object, schema, File.basename(file), errors)
  if errors.empty?
    puts "OK   #{File.basename(file)}"
  else
    total_errors += errors.size
    puts "FAIL #{File.basename(file)}"
    errors.each { |e| puts "     #{e}" }
  end
end

puts
if total_errors.zero?
  puts "All #{samples.size} sample payloads valid against event.v2.schema.json"
  exit 0
else
  puts "#{total_errors} violation(s) across samples"
  exit 1
end
