# frozen_string_literal: true

class AddAixleFlowToConnectorTypeEnum < ActiveRecord::Migration[8.1]
  disable_ddl_transaction!

  def up
    execute "ALTER TYPE public.connector_type ADD VALUE IF NOT EXISTS 'aixle_flow'"
  end

  def down
    raise ActiveRecord::IrreversibleMigration
  end
end
