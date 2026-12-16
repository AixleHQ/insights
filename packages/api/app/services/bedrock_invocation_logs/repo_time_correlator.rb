# frozen_string_literal: true

module BedrockInvocationLogs
  class RepoTimeCorrelator
    WINDOW = 4.hours

    Result = Struct.new(:project_id, :confidence, keyword_init: true)

    def self.call(organization_id:, user_id:, occurred_at:)
      new(organization_id:, user_id:, occurred_at:).call
    end

    def initialize(organization_id:, user_id:, occurred_at:)
      @organization_id = organization_id
      @user_id = user_id
      @occurred_at = occurred_at
    end

    def call
      return no_match if @user_id.blank? || @occurred_at.blank?

      distinct_project_ids = candidate_commits.distinct.pluck(:project_id)
      return no_match unless distinct_project_ids.size == 1

      Result.new(project_id: distinct_project_ids.first, confidence: confidence_for(distinct_project_ids.first))
    end

    private

    def no_match
      Result.new(project_id: nil, confidence: 0.0)
    end

    def candidate_commits
      ToolEvent
        .where(organization_id: @organization_id, user_id: @user_id, tool_name: %w[github gitlab bitbucket], event_type: "commit")
        .where.not(project_id: nil)
        .where(occurred_at: (@occurred_at - WINDOW)..(@occurred_at + WINDOW))
    end

    def confidence_for(project_id)
      nearest_delta = candidate_commits
        .where(project_id: project_id)
        .pluck(:occurred_at)
        .map { |t| (t - @occurred_at).abs }
        .min

      return 0.0 if nearest_delta.nil?

      [ 1.0 - (nearest_delta / WINDOW.to_f), 0.0 ].max
    end
  end
end
