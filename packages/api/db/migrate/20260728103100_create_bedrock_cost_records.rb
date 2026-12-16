# frozen_string_literal: true

class CreateBedrockCostRecords < ActiveRecord::Migration[8.1]
  def change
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
  end
end
