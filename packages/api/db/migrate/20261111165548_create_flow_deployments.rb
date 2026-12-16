# frozen_string_literal: true

class CreateFlowDeployments < ActiveRecord::Migration[8.1]
  def change
    create_table :flow_deployments, id: :uuid do |t|
      t.string :name, null: false
      t.string :kind, null: false, default: "hosted"
      t.string :secret_hash, null: false
      t.string :previous_secret_hash
      t.datetime :previous_secret_expires_at
      t.datetime :disabled_at
      t.datetime :last_claim_at

      t.timestamps
    end
  end
end
