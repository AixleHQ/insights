# frozen_string_literal: true

require "json-schema"

module EventContractHelper
  SCHEMA_PATH = Rails.root.join("schemas/event.v2.schema.json").freeze
  CONTRACT_COLUMNS = %w[
    id ingest_channel schema_version prompt_id occurred_at organization_id user_id
    principal_resolution project_id repository_id tool_name event_type model
    aggregation_level tokens_in tokens_out tokens_total cache_read_tokens
    cache_write_tokens duration_ms cost_usd cost_source created_at
  ].freeze

  def contract_event_hash(tool_event)
    row = tool_event.reload.attributes.slice(*CONTRACT_COLUMNS)
    row["occurred_at"] = tool_event.occurred_at.utc.iso8601(6)
    row["created_at"]  = tool_event.created_at.utc.iso8601(6)
    row["cost_usd"]    = row["cost_usd"]&.to_f
    row.compact
  end

  def contract_violations(tool_event)
    schema = JSON.parse(File.read(SCHEMA_PATH))
    schema["properties"].delete("metadata")
    schema.delete("$schema")
    schema.delete("$id")
    JSON::Validator.fully_validate(schema, contract_event_hash(tool_event))
  end

  RSpec::Matchers.define :satisfy_event_contract do
    match do |tool_event|
      @violations = contract_violations(tool_event)
      @violations.empty?
    end

    failure_message do
      "expected event to satisfy the canonical contract, violations:\n  #{@violations.join("\n  ")}"
    end
  end
end

RSpec.configure { |config| config.include EventContractHelper }
