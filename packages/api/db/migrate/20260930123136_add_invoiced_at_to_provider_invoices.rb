class AddInvoicedAtToProviderInvoices < ActiveRecord::Migration[8.1]
  def change
    # The invoice/payment date parsed from the receipt body ("Paid <Month DD, YYYY>").
    # Distinct from received_at (when the email arrived): a receipt forwarded today may
    # belong to last month's billing period, so monthly rollups group by invoiced_at.
    add_column :provider_invoices, :invoiced_at, :datetime
    add_index :provider_invoices, [ :organization_id, :invoiced_at ]
  end
end
