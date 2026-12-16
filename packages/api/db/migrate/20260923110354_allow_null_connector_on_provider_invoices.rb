# frozen_string_literal: true

# Deleting a connector must not erase billing history: invoices carry their own
# organization_id and stay queryable with the connector link nulled out. Relax the
# NOT NULL constraint and switch the FK to nullify on delete.
class AllowNullConnectorOnProviderInvoices < ActiveRecord::Migration[8.1]
  def up
    change_column_null :provider_invoices, :organization_connector_id, true

    remove_foreign_key :provider_invoices, :organization_connectors
    add_foreign_key :provider_invoices, :organization_connectors, on_delete: :nullify
  end

  def down
    remove_foreign_key :provider_invoices, :organization_connectors
    add_foreign_key :provider_invoices, :organization_connectors

    change_column_null :provider_invoices, :organization_connector_id, false
  end
end
