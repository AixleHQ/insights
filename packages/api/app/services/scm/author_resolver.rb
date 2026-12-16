# frozen_string_literal: true

module Scm
  # Resolves SCM pull/merge-request authors to org members for GitHub, GitLab and Bitbucket.
  # A provider login / account id is not an email, so PR authors cannot go through the commit
  # path's email -> member lookup directly. Sources, strongest first:
  #   1. the member's linked identity for that tool (UserToolAccount external_username or
  #      external_user_id, matched case-insensitively)
  #   2. a commit in the same sync whose provider author identity (GitHub login, Bitbucket
  #      account_id / uuid) and git email identify the member — the same email path commits use
  # Identifiers that match neither stay unresolved: their PRs are written with user_id nil and
  # surface in unattributed_prs, never dropped.
  class AuthorResolver
    # Keys under commit["author"] that carry a provider identity next to the git email.
    COMMIT_IDENTITY_KEYS = %w[login github_id username account_id uuid].freeze

    # @param organization_id [String]
    # @param tool_name [String] "github" | "gitlab" | "bitbucket"
    # @param member_by_email [Hash{String=>User}] downcased email -> user
    # @param commits [Array<Hash>] normalized commits ("author" => { "email", identity keys })
    def self.build(organization_id:, tool_name:, member_by_email:, commits: [])
      new(organization_id:, tool_name:, member_by_email:, commits:)
    end

    def initialize(organization_id:, tool_name:, member_by_email:, commits: [])
      @map = {}
      linked_users(organization_id, tool_name).each { |identifier, user| @map[identifier] ||= user }
      commits.each { |commit| index_commit(commit, member_by_email) }
    end

    # @param identifiers [Array<String, Integer, nil>] every identity the provider gives for the
    #   author (login, numeric id, account_id, uuid, …); the first one that resolves wins.
    # @return [User, nil]
    def resolve(*identifiers)
      identifiers.each do |identifier|
        key = normalize(identifier)
        next if key.nil?

        user = @map[key]
        return user if user
      end
      nil
    end

    private

    def index_commit(commit, member_by_email)
      author = commit["author"] || {}
      email = author["email"]&.downcase
      return if email.blank?

      user = member_by_email[email]
      return unless user

      COMMIT_IDENTITY_KEYS.each do |key|
        identifier = normalize(author[key])
        @map[identifier] ||= user if identifier
      end
    end

    def linked_users(organization_id, tool_name)
      accounts = UserToolAccount.joins(:organization_membership)
        .where(tool_name: tool_name, organization_memberships: { organization_id: organization_id })
        .pluck(:external_username, :external_user_id, "organization_memberships.user_id")
      users_by_id = User.where(id: accounts.map(&:last)).index_by(&:id)
      accounts.flat_map do |username, external_id, user_id|
        user = users_by_id[user_id]
        next [] unless user

        [ username, external_id ].filter_map { |identifier| (key = normalize(identifier)) && [ key, user ] }
      end
    end

    def normalize(identifier)
      value = identifier.to_s.strip.downcase
      value.empty? ? nil : value
    end
  end
end
