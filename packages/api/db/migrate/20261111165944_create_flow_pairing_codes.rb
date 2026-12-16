# frozen_string_literal: true

class CreateFlowPairingCodes < ActiveRecord::Migration[8.1]
  def change
    create_table :flow_pairing_codes, id: :uuid do |t|
      t.references :organization, null: false, foreign_key: true, type: :uuid
      t.string :code_hash, null: false
      t.references :issued_by_user, foreign_key: { to_table: :users, on_delete: :nullify }, type: :uuid
      t.datetime :expires_at, null: false
      t.datetime :redeemed_at
      t.references :redeemed_by_flow_deployment, foreign_key: { to_table: :flow_deployments }, type: :uuid

      t.timestamps
    end

    add_index :flow_pairing_codes, :code_hash, unique: true
  end
end
