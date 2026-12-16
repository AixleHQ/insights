class BackfillCanonicalColumnsOnToolEvents < ActiveRecord::Migration[8.1]
  disable_ddl_transaction!

  def up
    return say("skipped (SKIP_CANONICAL_BACKFILL set)") if skip?

    ToolEvents::CanonicalBackfill.call
  end

  def down
    return say("skipped (SKIP_CANONICAL_BACKFILL set)") if skip?

    ToolEvents::CanonicalBackfill.revert
  end

  private

  def skip?
    ActiveModel::Type::Boolean.new.cast(ENV["SKIP_CANONICAL_BACKFILL"]) || false
  end
end
