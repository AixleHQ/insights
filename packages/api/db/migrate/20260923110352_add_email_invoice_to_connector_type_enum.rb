# frozen_string_literal: true

# Adds the email_invoice value to the connector_type PG enum. ALTER TYPE ... ADD
# VALUE cannot run inside a transaction, and enum values cannot be dropped, so the
# down path is a documented no-op (the value is harmless if left in place).
class AddEmailInvoiceToConnectorTypeEnum < ActiveRecord::Migration[8.1]
  disable_ddl_transaction!

  def up
    execute <<~SQL
      ALTER TYPE public.connector_type ADD VALUE IF NOT EXISTS 'email_invoice';
    SQL
  end

  def down
    # PostgreSQL cannot remove a value from an enum type; leaving it in place is safe.
  end
end
