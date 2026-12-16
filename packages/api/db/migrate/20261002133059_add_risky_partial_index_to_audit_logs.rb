# frozen_string_literal: true

class AddRiskyPartialIndexToAuditLogs < ActiveRecord::Migration[8.1]
  # audit_logs is a regular table — CONCURRENTLY avoids ACCESS EXCLUSIVE lock
  # during deploy (same pattern as AddPerformanceIndexes).
  disable_ddl_transaction!

  def up
    # Drop any pre-existing invalid index before rebuilding. A failed concurrent
    # build leaves an INVALID index with the same name; IF NOT EXISTS would silently
    # skip the re-create, leaving the planner with an unusable index forever.
    execute "DROP INDEX CONCURRENTLY IF EXISTS public.index_audit_logs_on_tool_event_id_risky"
    execute <<-SQL
      CREATE INDEX CONCURRENTLY index_audit_logs_on_tool_event_id_risky
        ON public.audit_logs (tool_event_id)
        WHERE risk_level != 'none';
    SQL
  end

  def down
    execute "DROP INDEX CONCURRENTLY IF EXISTS public.index_audit_logs_on_tool_event_id_risky"
  end
end
