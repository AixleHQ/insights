# frozen_string_literal: true

module Scm
  # A merge commit (more than one parent) contributes no changed lines: the provider's per-commit
  # diff for it repeats the lines of the merged branch's own commits, so counting both double-counts
  # them. The merge commit is still stored and still counts as a commit.
  #
  # The decision is made where the line fields are written, so every reader of additions/deletions
  # (Scm::ActivityQuery, serializers, web) stays correct without knowing about merges.
  module MergeCommit
    # Explicit zero, not an absent field: a defined contribution that also keeps the commit out of the
    # backfill gap query (NOT (metadata ? 'additions')).
    ZERO_LINES = { additions: 0, deletions: 0, changed_files: 0 }.freeze

    # @param commit [Hash] normalised provider commit payload ("parent_count" nil when unknown)
    def self.merge?(commit)
      commit["parent_count"].to_i > 1
    end
  end
end
