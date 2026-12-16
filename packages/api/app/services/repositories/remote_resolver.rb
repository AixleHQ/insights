# frozen_string_literal: true

module Repositories
  # Resolves a git remote (any format) to a Repository, scoped to an organization
  # and/or user. Precedence mirrors the historical project lookup: an exact remote
  # match in the org scope wins over the owner scope, and both win over the
  # host-agnostic path fallback (which rescues SSH host aliases the client could
  # not canonicalize).
  #
  # Two kinds of repository rows can match (AIX-859):
  # - local repositories carry the normalized remote in `git_remote_url`;
  # - VCS-connector repositories (GitHub / GitLab / Bitbucket) never get a
  #   `git_remote_url` — their identity is `full_name` (`<owner>/<repo>`) plus the
  #   host of `html_url` / `url` / `clone_url`.
  #
  # Within each tier a repository linked to a project wins over an unlinked one,
  # so an unlinked duplicate never shadows the row that carries attribution.
  class RemoteResolver
    def initialize(organization_id: nil, user_id: nil)
      @organization_id = organization_id
      @user_id = user_id
    end

    # @param git_remote [String] raw or normalized remote URL
    # @return [Repository, nil]
    def call(git_remote)
      normalized = Project.normalize_git_remote(git_remote)
      return nil if normalized.blank?

      path = Project.git_remote_path(normalized)

      exact_match(normalized) ||
        connector_match(path, host: self.class.remote_host(normalized)) ||
        path_match(path) ||
        connector_match(path, host: nil)
    end

    # Host of a normalized `https://<host>/<path>` remote.
    def self.remote_host(normalized)
      normalized.to_s[%r{\Ahttps://([^/]+)/}, 1]
    end

    private

    attr_reader :organization_id, :user_id

    def exact_match(normalized)
      linked_first(local_scope(org_scope).where(git_remote_url: normalized)).first ||
        linked_first(local_scope(owner_scope).where(git_remote_url: normalized)).first
    end

    def path_match(path)
      return nil if path.blank?

      repository_by_path(local_scope(org_scope), path) ||
        repository_by_path(local_scope(owner_scope), path)
    end

    def repository_by_path(scope, path)
      linked_first(scope.where("repositories.git_remote_url LIKE ?", "%/#{Repository.sanitize_sql_like(path)}"))
        .find { |r| Project.git_remote_path(r.git_remote_url) == path }
    end

    # Connector-backed repositories matched on full_name. With `host:` the
    # repository's own URL must point at the same host (so github.com/a/b never
    # resolves a gitlab.com/a/b row); with `host: nil` it is the host-agnostic
    # fallback for SSH host aliases.
    def connector_match(path, host:)
      return nil if path.blank?

      repository_by_full_name(connector_scope(org_scope), path, host) ||
        repository_by_full_name(connector_scope(owner_scope), path, host)
    end

    def repository_by_full_name(scope, path, host)
      linked_first(scope.where("LOWER(repositories.full_name) = ?", path))
        .find { |r| host.nil? || repository_hosts(r).include?(host) }
    end

    def repository_hosts(repository)
      [ repository.html_url, repository.url, repository.clone_url ].filter_map do |url|
        self.class.remote_host(Project.normalize_git_remote(url))
      end
    end

    def linked_first(scope)
      scope.order(Arel.sql("repositories.project_id IS NULL, repositories.created_at"))
    end

    def local_scope(scope)
      scope.where.not(git_remote_url: nil)
    end

    def connector_scope(scope)
      scope.where(git_remote_url: nil).where.not(organization_connector_id: nil)
    end

    # Connector repositories synced by a background job may predate the
    # denormalized repositories.organization_id, so also scope through the
    # connector's organization.
    def org_scope
      return Repository.none if organization_id.blank?

      Repository.left_outer_joins(:organization_connector)
                .where("repositories.organization_id = :org OR organization_connectors.organization_id = :org",
                       org: organization_id)
    end

    def owner_scope
      return Repository.none if user_id.blank?

      Repository.where(owner_id: user_id)
    end
  end
end
