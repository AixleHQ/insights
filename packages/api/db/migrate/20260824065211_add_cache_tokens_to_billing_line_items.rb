# frozen_string_literal: true

class AddCacheTokensToBillingLineItems < ActiveRecord::Migration[8.1]
  def change
    add_column :billing_line_items, :cache_read_tokens, :bigint
    add_column :billing_line_items, :cache_write_tokens, :bigint
  end
end
