# frozen_string_literal: true

# Per-member monthly billing budget (AIX-719). Nullable: "not set" until an
# admin configures it. Independent of cost_threshold_cents, which stays a
# notify-only rolling-30-day alert; this is a calendar-month budget the billing
# drill-down compares projected spend against.
class AddMonthlyBudgetCentsToUserPersonalSettings < ActiveRecord::Migration[8.1]
  def change
    add_column :user_personal_settings, :monthly_budget_cents, :integer
  end
end
