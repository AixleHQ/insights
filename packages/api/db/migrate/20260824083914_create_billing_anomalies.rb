# frozen_string_literal: true

class CreateBillingAnomalies < ActiveRecord::Migration[8.1]
  def change
    create_table :billing_anomalies, id: :uuid, default: "gen_random_uuid()" do |t|
      t.references :organization, null: false, foreign_key: true, type: :uuid

      # negative_cost, orphan_user, daily_spike, unattributed_share, billed_vs_derived_divergence
      t.string :kind, null: false
      # org / user / provider
      t.string :scope_type, null: false
      # Nullable for org-scoped anomalies; user_id / provider string otherwise.
      t.string :scope_id

      t.jsonb :detail, null: false, default: {}
      t.decimal :cost_usd, precision: 14, scale: 6
      # info / warn / critical
      t.string :severity, null: false, default: "warn"
      # active / resolved
      t.string :status, null: false, default: "active"

      t.datetime :detected_at, null: false
      t.datetime :resolved_at

      t.timestamps
    end

    add_index :billing_anomalies, %i[organization_id status]
    add_index :billing_anomalies, %i[organization_id kind]

    # One active anomaly per (org, kind, scope) so a re-run upserts instead of piling up
    # duplicates. Partial on status='active' -- resolved rows are historical and unbounded.
    reversible do |dir|
      dir.up do
        execute <<~SQL.squish
          CREATE UNIQUE INDEX index_billing_anomalies_active_dedup
          ON billing_anomalies (
            organization_id, kind, scope_type, COALESCE(scope_id, '')
          )
          WHERE status = 'active'
        SQL
      end
      dir.down do
        execute "DROP INDEX IF EXISTS index_billing_anomalies_active_dedup"
      end
    end
  end
end
