# frozen_string_literal: true

module Billing
  # One project's changed-line row from Scm::ActivityQuery#lines_by_project.
  class LinesByProjectSerializer < ActivityRowSerializer
    row_attributes :project_id, :name, :slug, :additions, :deletions, :changed_lines, :partial
  end
end
