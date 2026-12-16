class AddLocalRemoteOriginToRepositories < ActiveRecord::Migration[8.1]
  def up
    add_column :repositories, :git_remote_url, :string
    add_column :repositories, :organization_id, :uuid
    add_column :repositories, :owner_id, :uuid

    change_column_null :repositories, :organization_connector_id, true
    change_column_null :repositories, :external_id, true

    # Denormalize organization_id from the connector for existing connector-synced repos.
    execute <<~SQL
      UPDATE repositories r
      SET organization_id = oc.organization_id
      FROM organization_connectors oc
      WHERE r.organization_connector_id = oc.id
        AND r.organization_id IS NULL
    SQL

    add_foreign_key :repositories, :organizations, column: :organization_id, on_delete: :cascade
    add_foreign_key :repositories, :users, column: :owner_id, on_delete: :cascade

    add_index :repositories, :organization_id, name: "index_repositories_on_organization_id"
    add_index :repositories, :owner_id, name: "index_repositories_on_owner_id"

    # The (connector, external_id) uniqueness must now ignore connector-less local
    # repositories (both columns NULL), so make it partial.
    remove_index :repositories, name: "idx_repositories_connector_external"
    add_index :repositories, [ :organization_connector_id, :external_id ],
      unique: true,
      where: "organization_connector_id IS NOT NULL AND external_id IS NOT NULL",
      name: "idx_repositories_connector_external"

    # One repository per normalized remote per org / per owner, mirroring projects.
    add_index :repositories, [ :organization_id, :git_remote_url ],
      unique: true,
      where: "organization_id IS NOT NULL AND git_remote_url IS NOT NULL",
      name: "index_repositories_on_org_and_git_remote_url"

    add_index :repositories, [ :owner_id, :git_remote_url ],
      unique: true,
      where: "owner_id IS NOT NULL AND git_remote_url IS NOT NULL",
      name: "index_repositories_on_owner_and_git_remote_url"
  end

  def down
    remove_index :repositories, name: "index_repositories_on_org_and_git_remote_url"
    remove_index :repositories, name: "index_repositories_on_owner_and_git_remote_url"

    remove_index :repositories, name: "idx_repositories_connector_external"
    add_index :repositories, [ :organization_connector_id, :external_id ],
      unique: true,
      name: "idx_repositories_connector_external"

    remove_index :repositories, name: "index_repositories_on_organization_id"
    remove_index :repositories, name: "index_repositories_on_owner_id"

    remove_foreign_key :repositories, column: :organization_id
    remove_foreign_key :repositories, column: :owner_id

    change_column_null :repositories, :external_id, false
    change_column_null :repositories, :organization_connector_id, false

    remove_column :repositories, :owner_id
    remove_column :repositories, :organization_id
    remove_column :repositories, :git_remote_url
  end
end
