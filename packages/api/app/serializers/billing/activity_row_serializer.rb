# frozen_string_literal: true

module Billing
  # Base for the SCM activity rollup serializers (PRs, changed lines, features). The rows come
  # from Scm::ActivityQuery as plain hashes. Keys stay snake_case — the billing endpoints'
  # existing wire contract (unlike BaseSerializer, which camelizes). Activity only: none of
  # these serializers carries a cost or spend field.
  class ActivityRowSerializer
    include Alba::Resource

    def self.row_attributes(*names)
      names.each { |name| attribute(name) { |row| row[name] } }
    end

    # Serializes an Array of rollup rows.
    def self.rows(rows)
      new(Array(rows)).serializable_hash
    end

    # Serializes one rollup hash (e.g. an unattributed bucket).
    def self.row(row)
      rows([ row ]).first
    end
  end
end
