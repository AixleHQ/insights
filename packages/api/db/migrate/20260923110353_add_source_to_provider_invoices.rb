class AddSourceToProviderInvoices < ActiveRecord::Migration[8.1]
  def change
    add_column :provider_invoices, :source, :string, null: false, default: "inbound"
    add_index :provider_invoices, [ :organization_connector_id, :source ]
  end
end
