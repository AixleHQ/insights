class AddNotNullToOrganizationSettingsValue < ActiveRecord::Migration[8.1]
  def up
    # Backfill any existing nulls to the column default before adding constraint.
    execute "UPDATE organization_settings SET value = '{}' WHERE value IS NULL"
    change_column_null :organization_settings, :value, false
  end

  def down
    change_column_null :organization_settings, :value, true
  end
end
