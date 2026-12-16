# frozen_string_literal: true

class CreateBillingLineItems < ActiveRecord::Migration[8.1]
  def change
    create_table :billing_line_items, id: :uuid, default: "gen_random_uuid()" do |t|
      t.references :organization, null: false, foreign_key: true, type: :uuid
      # Nullable: cloud_cost rows may not map to a specific connector row.
      t.references :organization_connector, foreign_key: true, type: :uuid
      t.references :user, foreign_key: true, type: :uuid
      t.references :project, foreign_key: true, type: :uuid

      t.string :provider, null: false
      t.string :billing_model, null: false
      t.string :period_grain, null: false

      t.date :period_start, null: false
      t.date :period_end, null: false

      # Usage attribution; subproduct is the Bedrock cloud_cost grain (Cost Explorer
      # does not break spend down by model).
      t.string :model
      t.string :subproduct

      # Authoritative cost. cost_source records provenance: provider-billed vs
      # ModelPricingService estimate (derived). estimated/variance carry the comparison.
      t.decimal :cost_usd, precision: 14, scale: 6, null: false, default: 0
      t.string :cost_source, null: false
      t.decimal :estimated_cost_usd, precision: 14, scale: 6
      t.decimal :variance_usd, precision: 14, scale: 6
      # Nil when cost is zero (divide-by-zero guard) -- not a fabricated 0%.
      t.decimal :variance_pct, precision: 14, scale: 6

      # Native fidelity: retains the provider's original amount + unit before USD
      # normalization (Cursor cents, Copilot premium requests/credits, seat counts).
      t.decimal :native_amount, precision: 14, scale: 6
      t.string :native_unit

      t.bigint :tokens_in
      t.bigint :tokens_out
      t.integer :quantity

      t.jsonb :metadata, null: false, default: {}

      t.timestamps
    end

    add_index :billing_line_items, %i[organization_id period_start],
              name: "index_billing_line_items_on_org_and_period"
    add_index :billing_line_items, %i[organization_id provider billing_model],
              name: "index_billing_line_items_on_org_provider_model"

    # Idempotency: one row per connector + provider + attribution key + period + subject.
    # COALESCE collapses NULLs so a re-project upserts instead of duplicating (Postgres treats
    # NULLs as distinct in a plain unique index). Raw SQL because of the mixed-type COALESCE.
    reversible do |dir|
      dir.up do
        execute <<~SQL.squish
          CREATE UNIQUE INDEX index_billing_line_items_idempotency
          ON billing_line_items (
            organization_id,
            COALESCE(organization_connector_id::text, ''),
            provider,
            COALESCE(model, subproduct, ''),
            period_start,
            COALESCE(user_id::text, ''),
            COALESCE(project_id::text, '')
          )
        SQL
      end
      dir.down do
        execute "DROP INDEX IF EXISTS index_billing_line_items_idempotency"
      end
    end
  end
end
