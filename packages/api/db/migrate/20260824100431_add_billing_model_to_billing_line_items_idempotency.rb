# frozen_string_literal: true

# Adds billing_model to the billing_line_items idempotency index (AIX-719). Splitting
# a Cursor invoice into distinct `pool` + `overage` forms means one connector produces two
# rows sharing the same (org, connector, provider, model/subproduct, period, user, project)
# tuple; without billing_model in the unique key they collide and the second overwrites the
# first. billing_model is NOT nullable, so it needs no COALESCE. Fully reversible: the down
# path restores the original 7-column index verbatim.
class AddBillingModelToBillingLineItemsIdempotency < ActiveRecord::Migration[8.1]
  def up
    execute "DROP INDEX IF EXISTS index_billing_line_items_idempotency"
    execute <<~SQL.squish
      CREATE UNIQUE INDEX index_billing_line_items_idempotency
      ON billing_line_items (
        organization_id,
        COALESCE(organization_connector_id::text, ''),
        provider,
        billing_model,
        COALESCE(model, subproduct, ''),
        period_start,
        COALESCE(user_id::text, ''),
        COALESCE(project_id::text, '')
      )
    SQL
  end

  def down
    execute "DROP INDEX IF EXISTS index_billing_line_items_idempotency"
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
end
