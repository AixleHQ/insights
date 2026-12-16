require 'rails_helper'

RSpec.describe ToolEvent, 'enum sync with the database' do
  def pg_enum_values(type_name)
    ActiveRecord::Base.connection.select_values(<<~SQL)
      SELECT e.enumlabel FROM pg_enum e
      JOIN pg_type t ON t.oid = e.enumtypid
      JOIN pg_namespace n ON n.oid = t.typnamespace
      WHERE n.nspname = 'public' AND t.typname = #{ActiveRecord::Base.connection.quote(type_name)}
      ORDER BY e.enumsortorder
    SQL
  end

  PG_ONLY_VALUES = { 'tool_name' => %w[otel] }.freeze

  {
    'tool_name'               => :TOOL_NAMES,
    'event_type'              => :EVENT_TYPES,
    'ingest_channel'          => :INGEST_CHANNELS,
    'cost_source'             => :COST_SOURCES,
    'principal_resolution'    => :PRINCIPAL_RESOLUTIONS,
    'aggregation_level'       => :AGGREGATION_LEVELS
  }.each do |pg_type, constant|
    it "keeps ToolEvent::#{constant} equal to the #{pg_type} PG enum" do
      expect(ToolEvent.const_get(constant) + PG_ONLY_VALUES.fetch(pg_type, [])).to match_array(pg_enum_values(pg_type))
    end
  end

  describe 'event.v2.schema.json' do
    let(:schema) { JSON.parse(Rails.root.join('schemas/event.v2.schema.json').read) }

    {
      'tool_name'            => :TOOL_NAMES,
      'event_type'           => :EVENT_TYPES,
      'ingest_channel'       => :INGEST_CHANNELS,
      'cost_source'          => :COST_SOURCES,
      'principal_resolution' => :PRINCIPAL_RESOLUTIONS,
      'aggregation_level'    => :AGGREGATION_LEVELS,
      'schema_version'       => :SCHEMA_VERSIONS
    }.each do |field, constant|
      it "lists the same #{field} values as ToolEvent::#{constant}" do
        expect(schema.dig('properties', field, 'enum')).to match_array(ToolEvent.const_get(constant))
      end
    end
  end

  describe 'canonical columns (no database defaults)' do
    let(:organization) { create(:organization) }

    it 'refuses a row that does not stamp them, in the model' do
      event = ToolEvent.new(organization: organization, tool_name: 'claude_code', event_type: 'chat',
                            occurred_at: Time.current)

      expect(event).not_to be_valid
      expect(event.errors.attribute_names).to include(:schema_version, :ingest_channel, :cost_source,
                                                       :principal_resolution, :aggregation_level)
    end

    it 'refuses a raw insert that does not stamp them, in the database' do
      sql = <<~SQL
        INSERT INTO timeseries.tool_events (organization_id, tool_name, event_type, occurred_at)
        VALUES ('#{organization.id}', 'claude_code', 'chat', now())
      SQL

      expect { ToolEvent.connection.execute(sql) }.to raise_error(ActiveRecord::NotNullViolation)
    end

    it 'rejects values outside the contract' do
      event = ToolEvent.new(organization: organization, tool_name: 'claude_code', event_type: 'chat',
                            occurred_at: Time.current, ingest_channel: 'carrier_pigeon')

      expect(event).not_to be_valid
      expect(event.errors[:ingest_channel]).to be_present
    end
  end
end
