# frozen_string_literal: true

module Projects
  # Collapses per-user rows of a project-scoped view so that authors who are
  # not current project contributors (AIX-861) fold into a single
  # "Unattributed" row, while their cost/tokens stay in the project totals.
  #
  # Generic over row shape: the caller names the user-id key and the numeric
  # keys to accumulate into the Unattributed row. Contributor rows pass through
  # unchanged and keep their original order; the Unattributed row (if any) is
  # appended last.
  #
  #   Projects::UnattributedFolder.call(
  #     rows, contributor_ids,
  #     user_id_key: :userId, sum_keys: %i[eventCount totalTokens costUsd],
  #     unattributed_overrides: { name: "Unattributed", email: nil }
  #   )
  class UnattributedFolder
    UNATTRIBUTED_USER_ID = nil

    def self.call(rows, contributor_ids, user_id_key:, sum_keys:, unattributed_overrides: {})
      new(rows, contributor_ids, user_id_key, sum_keys, unattributed_overrides).call
    end

    def initialize(rows, contributor_ids, user_id_key, sum_keys, unattributed_overrides)
      @rows = rows
      @contributor_ids = contributor_ids
      @user_id_key = user_id_key
      @sum_keys = sum_keys
      @unattributed_overrides = unattributed_overrides
    end

    def call
      contributors, non_contributors = rows.partition do |row|
        contributor_ids.include?(row[user_id_key])
      end

      return contributors if non_contributors.empty?

      contributors + [ unattributed_row(non_contributors) ]
    end

    private

    attr_reader :rows, :contributor_ids, :user_id_key, :sum_keys, :unattributed_overrides

    def unattributed_row(non_contributors)
      row = { user_id_key => UNATTRIBUTED_USER_ID }
      sum_keys.each do |key|
        row[key] = non_contributors.sum { |r| r[key] || 0 }
      end
      row.merge(unattributed_overrides)
    end
  end
end
