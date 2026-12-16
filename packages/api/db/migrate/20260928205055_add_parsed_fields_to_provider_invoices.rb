# frozen_string_literal: true

# Parsed invoice fields on provider_invoices (AIX-821, Stage C).
# Deliberately kept on the single ingest table rather than split into
# vendor_invoices/vendor_invoice_lines: the normalized split only earns its keep
# at projection time and is deferred until the billing plane reaches develop
# (see internal design notes).
class AddParsedFieldsToProviderInvoices < ActiveRecord::Migration[8.1]
  def change
    add_column :provider_invoices, :invoice_number, :string
    add_column :provider_invoices, :vendor_account_id, :string
    add_column :provider_invoices, :currency, :string
    add_column :provider_invoices, :subtotal, :decimal, precision: 14, scale: 2
    add_column :provider_invoices, :tax, :decimal, precision: 14, scale: 2
    add_column :provider_invoices, :total, :decimal, precision: 14, scale: 2
    add_column :provider_invoices, :amount_paid, :decimal, precision: 14, scale: 2
    add_column :provider_invoices, :parsed_lines, :jsonb, null: false, default: []
    add_column :provider_invoices, :parse_status, :string, null: false, default: "unparsed"

    add_index :provider_invoices, :parse_status
    # Invoice number is the natural key within a vendor account; a re-forwarded
    # duplicate must hit the same row. Partial index (nulls = not-yet-parsed rows).
    add_index :provider_invoices, [ :organization_id, :vendor_account_id, :invoice_number ],
              unique: true,
              where: "invoice_number IS NOT NULL",
              name: "idx_provider_invoices_natural_key"
  end
end
