# frozen_string_literal: true

class AddMoreClaudeCodeEventTypesToEventTypeEnum < ActiveRecord::Migration[8.1]
  disable_ddl_transaction!

  VALUES = %w[
    api_error
    api_retries_exhausted
    compaction
    hook_execution_start
    hook_execution_complete
    retention_sweep
    skill_activated
  ].freeze

  def up
    VALUES.each do |value|
      execute <<~SQL
        ALTER TYPE public.event_type ADD VALUE IF NOT EXISTS '#{value}';
      SQL
    end
  end

  def down
  end
end
