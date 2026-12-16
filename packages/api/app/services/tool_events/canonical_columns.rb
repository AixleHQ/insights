# frozen_string_literal: true

module ToolEvents
  module CanonicalColumns
    SCHEMA_VERSION = "v2"

    KEYS = %i[
      schema_version ingest_channel cost_source
      principal_resolution aggregation_level prompt_id
    ].freeze

    def self.for(ingest_channel:, user_id: nil, user_resolution: "native", cost_source: "server_estimated")
      channel = ingest_channel.to_s
      unless ToolEvent::INGEST_CHANNELS.include?(channel)
        raise ArgumentError, "unknown ingest_channel #{ingest_channel.inspect}"
      end

      {
        schema_version:       SCHEMA_VERSION,
        ingest_channel:       channel,
        cost_source:          cost_source,
        principal_resolution: user_id.present? ? user_resolution.to_s : "unresolved",
        aggregation_level:    "raw"
      }
    end

    def self.stamp(attributes, **options)
      attributes.merge(self.for(user_id: attributes[:user_id], **options))
    end
  end
end
