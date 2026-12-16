# frozen_string_literal: true

# Adds a typed token_type breakdown to usage line items so the daily invoice can be
# split by the SAME token_type (AIX-719, cost-model fidelity). The five PDF values
# are input_uncached / output / cache_read / cache_write_5m / cache_write_1h, with
# unknown -> other (never dropped). A single jsonb map keeps this additive and
# forward-compatible; the flat cache_read/write_tokens columns stay untouched for
# backward compatibility. Defaults to {} so existing rows read as an empty breakdown.
class AddTokenBreakdownToBillingLineItems < ActiveRecord::Migration[8.1]
  def change
    add_column :billing_line_items, :token_breakdown, :jsonb, null: false, default: {}
  end
end
