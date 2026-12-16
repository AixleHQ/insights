# frozen_string_literal: true

module Billing
  # One member's PR/MR count row from Scm::ActivityQuery#prs_by_user.
  class PrsByUserSerializer < ActivityRowSerializer
    row_attributes :user_id, :name, :email, :pr_count, :last_pr_at
  end
end
