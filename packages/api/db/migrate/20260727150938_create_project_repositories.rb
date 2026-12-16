class CreateProjectRepositories < ActiveRecord::Migration[8.1]
  def up
    create_table :project_repositories, id: :uuid do |t|
      t.references :project, null: false, foreign_key: { on_delete: :cascade }, type: :uuid
      t.references :repository, null: false, foreign_key: { on_delete: :cascade }, type: :uuid
      t.boolean :is_primary, null: false, default: false

      t.timestamps
    end

    add_index :project_repositories, [ :project_id, :repository_id ], unique: true,
      name: "index_project_repositories_on_project_and_repository"

    # At most one primary project link per repository.
    add_index :project_repositories, :repository_id, unique: true,
      where: "is_primary", name: "index_project_repositories_on_primary_repository"

    # Backfill: every repository currently linked to a project becomes that
    # project's primary link. Idempotent so re-running is safe.
    execute <<~SQL
      INSERT INTO project_repositories (id, project_id, repository_id, is_primary, created_at, updated_at)
      SELECT gen_random_uuid(), r.project_id, r.id, TRUE, NOW(), NOW()
      FROM repositories r
      WHERE r.project_id IS NOT NULL
      ON CONFLICT (project_id, repository_id) DO NOTHING
    SQL
  end

  def down
    drop_table :project_repositories
  end
end
