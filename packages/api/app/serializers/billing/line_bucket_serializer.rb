# frozen_string_literal: true

module Billing
  # Unattributed / no-project line totals from Scm::ActivityQuery (#unattributed_lines,
  # #no_project_lines).
  class LineBucketSerializer < ActivityRowSerializer
    row_attributes :additions, :deletions, :changed_lines, :partial
  end
end
