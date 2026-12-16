class AddAttributionRunToOrganizations < ActiveRecord::Migration[8.1]
  def change
    add_column :organizations, :attribution_requested_at, :datetime
    add_column :organizations, :attribution_started_at, :datetime
    add_column :organizations, :attribution_finished_at, :datetime
    add_column :organizations, :attribution_last_result, :jsonb
  end
end
