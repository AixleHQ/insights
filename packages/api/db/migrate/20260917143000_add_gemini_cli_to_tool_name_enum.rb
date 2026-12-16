# frozen_string_literal: true

class AddGeminiCliToToolNameEnum < ActiveRecord::Migration[8.1]
  def up
    execute "ALTER TYPE public.tool_name ADD VALUE IF NOT EXISTS 'gemini_cli'"
  end

  def down
    raise ActiveRecord::IrreversibleMigration
  end
end
