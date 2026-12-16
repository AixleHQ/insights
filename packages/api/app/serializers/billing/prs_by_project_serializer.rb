# frozen_string_literal: true

module Billing
  # One project's PR/MR count row from Scm::ActivityQuery#prs_by_project.
  class PrsByProjectSerializer < ActivityRowSerializer
    row_attributes :project_id, :name, :slug, :pr_count, :last_pr_at
  end
end
