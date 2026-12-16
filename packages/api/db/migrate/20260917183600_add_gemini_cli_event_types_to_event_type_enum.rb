# frozen_string_literal: true

class AddGeminiCliEventTypesToEventTypeEnum < ActiveRecord::Migration[8.1]
  disable_ddl_transaction!

  VALUES = %w[
    semantic_duplicate
    model_routing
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
