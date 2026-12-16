# frozen_string_literal: true

class AddOtlpEventTypesToEventTypeEnum < ActiveRecord::Migration[8.1]
  disable_ddl_transaction!

  VALUES = %w[
    tool_decision
    api_request
    user_prompt
    assistant_response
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
