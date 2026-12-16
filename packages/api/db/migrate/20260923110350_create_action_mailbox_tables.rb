# frozen_string_literal: true

# ActionMailbox install (mirrors the framework generator, adapted to this app's
# UUID primary keys and :sql schema format). Stores raw inbound emails so the
# InvoicesMailbox can route provider invoices to the right organization connector.
class CreateActionMailboxTables < ActiveRecord::Migration[8.1]
  def change
    create_table :action_mailbox_inbound_emails, id: :uuid do |t|
      t.integer :status, default: 0, null: false
      t.string  :message_id, null: false
      t.string  :message_checksum, null: false

      t.timestamps

      t.index [ :message_id, :message_checksum ],
              name: "index_action_mailbox_inbound_emails_uniqueness",
              unique: true
    end
  end
end
