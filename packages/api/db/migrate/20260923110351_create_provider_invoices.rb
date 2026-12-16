# frozen_string_literal: true

# Raw inbound provider invoices (step 1: ingest only). Parsing/extraction columns
# are added in a later step. message_id is the dedup key against re-delivered mail.
class CreateProviderInvoices < ActiveRecord::Migration[8.1]
  def change
    create_table :provider_invoices, id: :uuid do |t|
      t.references :organization, null: false, type: :uuid, foreign_key: true
      t.references :organization_connector, null: false, type: :uuid, foreign_key: true

      t.string   :provider, null: false, default: "anthropic"
      t.string   :message_id, null: false
      t.string   :from_address
      t.string   :subject
      t.datetime :received_at, null: false
      t.string   :raw_status, null: false, default: "received"

      t.timestamps
    end

    add_index :provider_invoices, [ :organization_id, :message_id ],
              unique: true,
              name: "index_provider_invoices_on_org_and_message_id"
  end
end
