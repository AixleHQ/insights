# frozen_string_literal: true

# Pointer to the encrypted raw MIME held in InvoiceRawStore (AIX-821).
# Replaces the Active Storage attachment for the full message: financial source
# documents live in a dedicated encrypted bucket with long retention, not the
# shared Active Storage bucket. Nullable — historical rows and self-tests may lack it.
class AddRawKeyToProviderInvoices < ActiveRecord::Migration[8.1]
  def change
    add_column :provider_invoices, :raw_key, :string
  end
end
