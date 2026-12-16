# frozen_string_literal: true

# Batches COUNT / SUM(cost_usd) / MAX(occurred_at) for tool_events grouped by project_id.
#
# Defense-in-depth: callers must pass an authorization context (either an
# `organization_id`, a `user_id`, or both). Even though callers are expected to
# authorize project IDs first via `authorized_scope`, this constraint ensures a
# forgotten authorization can never leak cross-org aggregates through this builder.
#
# For an org project list, pass `organization_id:` (events match by org).
# For a personal project list, pass `user_id:` (events match by owner).
# `organization_id:` accepts a single id or an array of ids (a list spanning several orgs).
# For a mixed list, pass both — they're combined as `(org_id IN ?) OR (user_id = ?)`.
class ProjectToolEventAggregates
  Stat = Data.define(:event_count, :total_cost_usd, :last_event_at)
  RepositoryStat = Data.define(:repository_id, :event_count, :tokens_total, :total_cost_usd, :last_event_at)

  class << self
    # @param ids [Array<String>] project UUIDs
    # @param organization_id [String, Array<String>, nil] org scope(s) for events on org projects
    # @param user_id [String, nil] user scope for events on personal projects
    # @param restrict_to_user_id [String, nil] AND-filter — when set, only count this user's
    #   events (used to scope aggregates to the requesting member on non-owner requests)
    # @return [Hash<String, Stat>] stats per project_id (projects with no events are omitted)
    def for_project_ids(ids, organization_id: nil, user_id: nil, restrict_to_user_id: nil)
      ids = ids.compact.uniq
      return {} if ids.empty?
      if organization_id.blank? && user_id.blank?
        raise ArgumentError, "must supply organization_id and/or user_id for defense-in-depth scoping"
      end

      scope = ToolEvent.where(project_id: ids)
      scope = apply_principal_scope(scope, organization_id: organization_id, user_id: user_id)
      scope = scope.where(user_id: restrict_to_user_id) if restrict_to_user_id.present?

      scope
        .group(:project_id)
        .pluck(
          :project_id,
          Arel.sql("COUNT(*)"),
          Arel.sql("COALESCE(SUM(cost_usd), 0)"),
          Arel.sql("MAX(occurred_at)")
        )
        .to_h do |project_id, count, cost_sum, last_at|
          [
            project_id,
            Stat.new(
              event_count: count.to_i,
              total_cost_usd: cost_sum.to_f,
              last_event_at: last_at
            )
          ]
        end
    end

    # Per-repository breakdown for a single project over an optional time range.
    # Only events with a non-null repository_id are grouped; unattributed events are
    # excluded. Ordered by total cost descending so the heaviest repos surface first.
    #
    # @param project_id [String] project UUID
    # @param organization_id [String, nil] org scope (org projects)
    # @param user_id [String, nil] owner scope (personal projects)
    # @param range [Range, nil] occurred_at range filter
    # @return [Array<RepositoryStat>]
    def by_repository(project_id:, organization_id: nil, user_id: nil, range: nil)
      if organization_id.blank? && user_id.blank?
        raise ArgumentError, "must supply organization_id and/or user_id for defense-in-depth scoping"
      end

      scope = ToolEvent.where(project_id: project_id).where.not(repository_id: nil)
      scope = apply_principal_scope(scope, organization_id: organization_id, user_id: user_id)
      scope = scope.where(occurred_at: range) if range

      scope
        .group(:repository_id)
        .order(Arel.sql("COALESCE(SUM(cost_usd), 0) DESC"))
        .pluck(
          :repository_id,
          Arel.sql("COUNT(*)"),
          Arel.sql("COALESCE(SUM(tokens_total), 0)"),
          Arel.sql("COALESCE(SUM(cost_usd), 0)"),
          Arel.sql("MAX(occurred_at)")
        )
        .map do |repository_id, count, tokens, cost_sum, last_at|
          RepositoryStat.new(
            repository_id: repository_id,
            event_count: count.to_i,
            tokens_total: tokens.to_i,
            total_cost_usd: cost_sum.to_f,
            last_event_at: last_at
          )
        end
    end

    # Per-repository breakdown for an explicit set of repository ids over an
    # optional time range. Used for project views where the repo set spans the
    # project's primary-owned repos AND repos linked for visibility only — those
    # linked repos' events carry a DIFFERENT project_id (the primary), so we
    # aggregate by repository_id rather than project_id.
    #
    # @param repository_ids [Array<String>] repository UUIDs
    # @param organization_id [String, nil] org scope (defense-in-depth)
    # @param user_id [String, nil] owner scope (defense-in-depth)
    # @param range [Range, nil] occurred_at range filter
    # @return [Array<RepositoryStat>]
    def by_repository_ids(repository_ids:, organization_id: nil, user_id: nil, range: nil)
      if organization_id.blank? && user_id.blank?
        raise ArgumentError, "must supply organization_id and/or user_id for defense-in-depth scoping"
      end

      repository_ids = repository_ids.compact.uniq
      return [] if repository_ids.empty?

      scope = ToolEvent.where(repository_id: repository_ids)
      scope = apply_principal_scope(scope, organization_id: organization_id, user_id: user_id)
      scope = scope.where(occurred_at: range) if range

      scope
        .group(:repository_id)
        .order(Arel.sql("COALESCE(SUM(cost_usd), 0) DESC"))
        .pluck(
          :repository_id,
          Arel.sql("COUNT(*)"),
          Arel.sql("COALESCE(SUM(tokens_total), 0)"),
          Arel.sql("COALESCE(SUM(cost_usd), 0)"),
          Arel.sql("MAX(occurred_at)")
        )
        .map do |repository_id, count, tokens, cost_sum, last_at|
          RepositoryStat.new(
            repository_id: repository_id,
            event_count: count.to_i,
            tokens_total: tokens.to_i,
            total_cost_usd: cost_sum.to_f,
            last_event_at: last_at
          )
        end
    end

    private

    def apply_principal_scope(scope, organization_id:, user_id:)
      if organization_id.present? && user_id.present?
        scope.where(organization_id: organization_id).or(scope.where(user_id: user_id))
      elsif organization_id.present?
        scope.where(organization_id: organization_id)
      else
        scope.where(user_id: user_id)
      end
    end
  end
end
