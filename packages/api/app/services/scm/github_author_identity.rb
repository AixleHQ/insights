# frozen_string_literal: true

module Scm
  # Extracts the GitHub login behind a commit author. Web-UI commits (merge buttons, inline edits)
  # are signed with "<id>+<login>@users.noreply.github.com", which never matches a member email,
  # so the login is the only stable handle on who made them.
  module GithubAuthorIdentity
    # Underscore covers Enterprise Managed User logins ("jdoe_acme"). GHES hosts use
    # users.noreply.<host> and are not handled.
    NOREPLY = /\A(?:\d+\+)?([a-z\d][a-z\d_-]{0,38})@users\.noreply\.github\.com\z/i

    module_function

    def login_from(email:, login:)
      return login.downcase if login.present?

      email.to_s.strip.match(NOREPLY)&.captures&.first&.downcase
    end
  end
end
