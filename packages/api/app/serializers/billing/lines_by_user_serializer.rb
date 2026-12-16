# frozen_string_literal: true

module Billing
  # One member's changed-line row from Scm::ActivityQuery#lines_by_user.
  class LinesByUserSerializer < ActivityRowSerializer
    row_attributes :user_id, :name, :email, :additions, :deletions, :changed_lines,
                   :commit_count, :partial
  end
end
