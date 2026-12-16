# frozen_string_literal: true

# Origin-verification fields for inbound invoices (AIX-821).
# dkim/spf/dmarc are the parsed Authentication-Results outcomes (null = unknown /
# not asserted). `trust` is the derived posture used downstream to decide whether a
# projected cost is trusted or held for review — it is advisory, never a silent drop.
class AddTrustFieldsToProviderInvoices < ActiveRecord::Migration[8.1]
  def change
    add_column :provider_invoices, :dkim_pass, :boolean
    add_column :provider_invoices, :spf_pass, :boolean
    add_column :provider_invoices, :dmarc_pass, :boolean
    add_column :provider_invoices, :trust, :string, null: false, default: "unverified"

    add_index :provider_invoices, :trust
  end
end
