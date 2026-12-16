# frozen_string_literal: true

class AddSubagentCompletedToEventTypeEnum < ActiveRecord::Migration[8.1]
  disable_ddl_transaction!

  def up
    execute <<~SQL
      ALTER TYPE public.event_type ADD VALUE IF NOT EXISTS 'subagent_completed';
    SQL
  end

  def down
  end
end
