# frozen_string_literal: true

class DropBedrockCostRecords < ActiveRecord::Migration[8.1]
  ORGANIZATION_SLUG = "dualboot-partners"
  COST_ALLOCATION_TAG_KEY = "subproduct"

  def up
    drop_table :bedrock_cost_records, id: :uuid do |t|
      t.references :organization, null: false, foreign_key: true, type: :uuid
      t.references :organization_connector, null: false, foreign_key: true, type: :uuid
      t.string :subproduct, null: false, default: "untagged"
      t.date :period_start, null: false
      t.date :period_end, null: false
      t.decimal :cur_cost_usd, precision: 10, scale: 6, null: false, default: 0
      t.decimal :estimated_cost_usd, precision: 10, scale: 6, null: false, default: 0
      t.decimal :variance_usd, precision: 10, scale: 6, null: false, default: 0
      t.decimal :variance_pct, precision: 10, scale: 6
      t.string :source, null: false, default: "cost_explorer"
      t.datetime :synced_at, null: false
      t.timestamps

      t.index %i[organization_connector_id subproduct period_start],
              unique: true,
              name: "index_bedrock_cost_records_on_connector_subproduct_period"
    end

    remove_cost_allocation_tag_key
  end

  def down
    create_table :bedrock_cost_records, id: :uuid, default: "gen_random_uuid()" do |t|
      t.references :organization, null: false, foreign_key: true, type: :uuid
      t.references :organization_connector, null: false, foreign_key: true, type: :uuid
      t.string :subproduct, null: false, default: "untagged"
      t.date :period_start, null: false
      t.date :period_end, null: false
      t.decimal :cur_cost_usd, precision: 10, scale: 6, null: false, default: 0
      t.decimal :estimated_cost_usd, precision: 10, scale: 6, null: false, default: 0
      t.decimal :variance_usd, precision: 10, scale: 6, null: false, default: 0
      t.decimal :variance_pct, precision: 10, scale: 6
      t.string :source, null: false, default: "cost_explorer"
      t.datetime :synced_at, null: false
      t.timestamps
    end

    add_index :bedrock_cost_records,
              %i[organization_connector_id subproduct period_start],
              unique: true,
              name: "index_bedrock_cost_records_on_connector_subproduct_period"

    restore_cost_allocation_tag_key
  end

  private

  def remove_cost_allocation_tag_key
    bedrock_connector&.tap { |c| c.update!(config: c.config.except("cost_allocation_tag_key")) }
  end

  def restore_cost_allocation_tag_key
    bedrock_connector&.tap { |c| c.update!(config: c.config.merge("cost_allocation_tag_key" => COST_ALLOCATION_TAG_KEY)) }
  end

  def bedrock_connector
    organization = Organization.find_by(slug: ORGANIZATION_SLUG)
    return nil if organization.nil?

    organization.organization_connectors.find_by(connector_type: "bedrock")
  end
end
