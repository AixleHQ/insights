# frozen_string_literal: true

module Ai
  class ProjectCorrelationService
    Result = Data.define(:project, :reason)

    def self.resolve(organization:, project_name:)
      name = project_name.to_s.strip
      return Result.new(project: nil, reason: :blank) if name.empty?

      matches = Project.active
        .where(organization_id: organization.id)
        .where("LOWER(name) = LOWER(?)", name)
        .limit(2)
        .to_a

      case matches.size
      when 1 then Result.new(project: matches.first, reason: nil)
      when 0 then Result.new(project: nil, reason: :no_match)
      else        Result.new(project: nil, reason: :ambiguous)
      end
    end
  end
end
