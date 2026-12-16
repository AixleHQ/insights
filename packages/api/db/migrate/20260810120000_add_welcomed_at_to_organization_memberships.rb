class AddWelcomedAtToOrganizationMemberships < ActiveRecord::Migration[8.1]
  def change
    add_column :organization_memberships, :welcomed_at, :datetime
  end
end
