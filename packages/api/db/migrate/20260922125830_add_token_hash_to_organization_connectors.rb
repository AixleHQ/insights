class AddTokenHashToOrganizationConnectors < ActiveRecord::Migration[8.1]
  def change
    add_column :organization_connectors, :token_hash, :string

    add_index :organization_connectors, :token_hash,
              unique: true,
              where: "token_hash IS NOT NULL",
              name: "idx_organization_connectors_token_hash"
  end
end
