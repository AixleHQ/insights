# frozen_string_literal: true

class CreateBedrockSubproductMappings < ActiveRecord::Migration[8.1]
  def change
    create_table :bedrock_subproduct_mappings, id: :uuid do |t|
      t.references :organization_connector, null: false, foreign_key: true, type: :uuid
      t.string :subproduct, null: false
      t.references :project, null: false, foreign_key: { on_delete: :cascade }, type: :uuid

      t.timestamps
    end

    add_index :bedrock_subproduct_mappings, %i[organization_connector_id subproduct], unique: true,
              name: "idx_bedrock_subproduct_mappings_on_connector_and_subproduct"
  end
end
