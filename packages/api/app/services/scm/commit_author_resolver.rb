# frozen_string_literal: true

module Scm
  # Resolves a commit author to an organization member: by email first, then by the GitHub login
  # (explicit, or parsed from a noreply email) via UserToolAccount(github, login).
  #
  # A commit that matches a member by email *and* carries a GitHub login proves that login belongs
  # to the member (GitHub only sets the login when the email is verified on that account), so the
  # resolver learns it. Later commits by the same login — web-UI merges signed with a noreply
  # address — then attribute without anyone mapping identities by hand.
  #
  # One instance per sync run: members and known logins are loaded once.
  class CommitAuthorResolver
    attr_reader :learned_count

    def initialize(organization:, tool_name: "github")
      @organization = organization
      @tool_name = tool_name
      @learned_count = 0
      @rejected = Set.new
    end

    def resolve(email:, login:)
      normalized_email = email.to_s.strip.downcase
      login = GithubAuthorIdentity.login_from(email: normalized_email, login: login)

      user = members_by_email[normalized_email] if normalized_email.present?
      if user
        learn(user, login) if login
        return user
      end

      users_by_login[login] if login
    end

    private

    attr_reader :organization, :tool_name

    def members_by_email
      @members_by_email ||= organization.members.index_by { |member| member.email.downcase }
    end

    def users_by_login
      @users_by_login ||= UserToolAccount
        .joins(:organization_membership)
        .includes(organization_membership: :user)
        .where(tool_name: tool_name, organization_memberships: { organization_id: organization.id })
        .where.not(external_user_id: [ nil, "" ])
        .order(:created_at, :id)
        .each_with_object({}) do |account, map|
          map[account.external_user_id.downcase] ||= account.organization_membership.user
        end
    end

    def learn(user, login)
      known = users_by_login[login]
      return if known == user
      # A mismatch repeats for every commit of that member in the run; decide it once.
      return if @rejected.include?([ user.id, login ])
      return skip_learning(user, login, "already linked to another member") if known

      membership = organization.organization_memberships.find_by(user_id: user.id)
      return unless membership

      learned = organization.with_lock { persist_identity(membership, user, login) }
      return unless learned

      users_by_login[login] = user
      @learned_count += 1
    rescue ActiveRecord::RecordInvalid, ActiveRecord::RecordNotUnique => e
      skip_learning(user, login, e.message)
    end

    def persist_identity(membership, user, login)
      account = membership.user_tool_accounts.find_by(tool_name: tool_name)

      if account.nil?
        membership.user_tool_accounts.create!(tool_name: tool_name, external_user_id: login)
      elsif account.external_user_id.blank?
        account.update!(external_user_id: login)
      elsif account.external_user_id.casecmp?(login)
        return false
      else
        skip_learning(user, login, "member already linked to #{account.external_user_id}")
        return false
      end

      true
    end

    def skip_learning(user, login, reason)
      @rejected << [ user.id, login ]
      Rails.logger.warn("[Scm::CommitAuthorResolver] Not linking #{tool_name} login #{login} to user #{user.id} in org #{organization.id}: #{reason}")
      false
    end
  end
end
