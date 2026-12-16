# frozen_string_literal: true

module Billing
  # One ticket-ref row from Scm::ActivityQuery#features_by_project. Activity only.
  class FeatureSliceSerializer < ActivityRowSerializer
    row_attributes :ref, :commits, :prs, :additions, :deletions, :changed_lines,
                   :lines_partial, :participants
  end
end
