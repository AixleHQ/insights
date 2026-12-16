# frozen_string_literal: true

class AddCodexEventTypesToEventTypeEnum < ActiveRecord::Migration[8.1]
  disable_ddl_transaction!

  VALUES = %w[
    transport
    startup_phase
    turn_ttft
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
