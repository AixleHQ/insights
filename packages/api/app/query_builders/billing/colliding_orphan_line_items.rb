# frozen_string_literal: true

module Billing
  # Deletes already-disconnected (organization_connector_id IS NULL) billing line items that
  # would collide with a connector's own rows once those rows are nullified (AIX-884).
  #
  # Nullifying organization_connector_id turns it into '' in index_billing_line_items_idempotency,
  # so an orphan left by an earlier disconnect of the same period would raise a unique violation.
  # The stale orphan is dropped in favour of the fresh re-synced row.
  class CollidingOrphanLineItems
    SQL = <<~SQL.squish
      DELETE FROM billing_line_items orphan
      USING billing_line_items mine
      WHERE mine.organization_connector_id = :connector_id
        AND orphan.organization_connector_id IS NULL
        AND orphan.organization_id = mine.organization_id
        AND orphan.provider = mine.provider
        AND orphan.billing_model = mine.billing_model
        AND COALESCE(orphan.model, orphan.subproduct, '') = COALESCE(mine.model, mine.subproduct, '')
        AND orphan.period_start = mine.period_start
        AND orphan.user_id IS NOT DISTINCT FROM mine.user_id
        AND orphan.project_id IS NOT DISTINCT FROM mine.project_id
    SQL

    def self.call(connector)
      new(connector).call
    end

    def initialize(connector)
      @connector = connector
    end

    # Returns the number of orphan rows deleted.
    def call
      sql = BillingLineItem.sanitize_sql_array([ SQL, { connector_id: @connector.id } ])
      BillingLineItem.connection.delete(sql)
    end
  end
end
