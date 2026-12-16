class AddManualVerificationToProviderInvoices < ActiveRecord::Migration[8.1]
  def change
    # Human vouch for a held (forwarded/unverified origin) invoice. Kept separate
    # from the derived `trust` posture so the origin signal stays auditable — a
    # manual verify layers on top, it never rewrites what the auth headers said.
    add_column :provider_invoices, :manually_verified_at, :datetime
    add_reference :provider_invoices, :manually_verified_by,
                  null: true, foreign_key: { to_table: :users }, type: :uuid
  end
end
