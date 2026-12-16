# frozen_string_literal: true

module Ai
  class CorrelationService
    class << self
      STRATEGIES = [
        [ "direct_user_id", 1.00, :find_by_user_id ],
        [ "email",          0.95, :find_by_email ],
        [ "tool_account",   0.90, :find_by_tool_account ],
        [ "git_email",      0.85, :find_by_git_email ],
        [ "machine_id",     0.70, :find_by_machine_id ],
        [ "ip_address",     0.50, :find_by_ip_address ]
      ].freeze

      def correlate(organization:, event_data:)
        STRATEGIES.each do |method, confidence, finder|
          user = send(finder, organization, event_data)
          next unless user

          return { user: user, confidence: confidence, correlation_method: method }
        end

        { user: nil, confidence: 0, correlation_method: nil }
      end

      def member_by_email(organization, email)
        normalized = email.to_s.strip.downcase
        return nil if normalized.empty?

        organization.members.find_by(email: normalized)
      end

      LOOKBACK = 7.days
      BATCH_SIZE = 1000
      PROJECT_CORRELATION = { "project_correlation_method" => "project_name" }.freeze
      NO_MATCH = { user: nil, confidence: 0, correlation_method: nil }.freeze

      # tool_name / ingest_channel narrow the scan — AiUsageSyncJob attributes the whole window it
      # just synced, and AttributionJob's daily billing pass re-checks provider_sync events, both
      # reaching far past LOOKBACK.
      def correlate_unattributed(organization:, min_confidence: 0.7, since: LOOKBACK.ago, batch_size: BATCH_SIZE,
                                 tool_name: nil, ingest_channel: nil)
        results = { correlated: 0, failed: 0, projects_correlated: 0 }
        users = {}
        projects = {}
        # FR-23: OTLP usage is never attributed to an org viewer.
        viewer_ids = organization.organization_memberships.viewers.pluck(:user_id).to_set

        unattributed_scope(organization, since, tool_name:, ingest_channel:).in_batches(
          of: batch_size, cursor: [ :occurred_at, :id ], order: [ :desc, :desc ]
        ) do |batch|
          user_updates = Hash.new { |hash, key| hash[key] = [] }
          project_updates = Hash.new { |hash, key| hash[key] = [] }

          batch.select(:id, :occurred_at, :user_id, :project_id, :tool_name, :metadata, :ingest_channel).each do |event|
            if event.user_id.nil?
              event_data = extract_event_data(event)
              result = users[event_data] ||= correlate(organization: organization, event_data: event_data)
              result = NO_MATCH if event.ingest_channel == "otlp" && viewer_ids.include?(result[:user]&.id)
              outcome = user_outcome(result, min_confidence)
              user_updates[outcome] << event if outcome
              results[outcome&.first ? :correlated : :failed] += 1
            end

            next unless event.project_id.nil?

            name = event.metadata["project_name"].to_s.strip.downcase
            next if name.empty?

            project = projects.fetch(name) do
              projects[name] = Ai::ProjectCorrelationService.resolve(organization: organization, project_name: name).project
            end
            project_updates[project.id] << event if project
          end

          user_updates.each { |(user_id, markers), events| write_user_outcome(events, user_id, markers) }
          project_updates.each do |project_id, events|
            write_project(events, project_id)
            results[:projects_correlated] += events.size
          end
        end

        results
      end

      private

      def unattributed_scope(organization, since, tool_name: nil, ingest_channel: nil)
        scope = ToolEvent.where(organization_id: organization.id)
          .where(occurred_at: since..)
          .where("user_id IS NULL OR (project_id IS NULL AND metadata ? 'project_name')")
        scope = scope.where(tool_name: tool_name) if tool_name
        scope = scope.where(ingest_channel: ingest_channel) if ingest_channel
        scope
      end

      def user_outcome(result, min_confidence)
        return nil unless result[:user]

        markers = {
          "correlation_method" => result[:correlation_method],
          "correlation_confidence" => result[:confidence]
        }

        if result[:confidence] >= min_confidence
          [ result[:user].id, markers.merge("candidate_user_id" => nil) ]
        else
          [ nil, markers.merge("candidate_user_id" => result[:user].id.to_s) ]
        end
      end

      def write_user_outcome(events, user_id, markers)
        scope = events_scope(events).where(user_id: nil)
        if user_id
          scope.update_all([ "user_id = ?, metadata = metadata || ?::jsonb", user_id, markers.to_json ])
        else
          scope.update_all([ "metadata = metadata || ?::jsonb", markers.to_json ])
        end
      end

      def write_project(events, project_id)
        events_scope(events).where(project_id: nil)
          .update_all([ "project_id = ?, metadata = metadata || ?::jsonb", project_id, PROJECT_CORRELATION.to_json ])
      end

      def events_scope(events)
        ToolEvent.where(id: events.map(&:id), occurred_at: events.map(&:occurred_at).minmax.then { |min, max| min..max })
      end


      def find_by_user_id(organization, event_data)
        user_id = event_data[:user_id]
        return nil unless user_id.present?

        organization.members.find_by(id: user_id)
      end

      def find_by_email(organization, event_data)
        member_by_email(organization, event_data[:email])
      end

      def find_by_tool_account(organization, event_data)
        tool_name = event_data[:tool_name]
        external_id = event_data[:external_user_id]
        return nil unless tool_name.present? && external_id.present?

        # GitHub logins are case-insensitive (manual mappings may keep the display casing); other
        # providers' ids are opaque and stay exact.
        accounts = UserToolAccount.joins(:user).where(tool_name: tool_name)
        accounts = if tool_name == "github"
          accounts.where("LOWER(user_tool_accounts.external_user_id) = ?", external_id.to_s.downcase)
        else
          accounts.where(external_user_id: external_id)
        end
        account = accounts
          .where(users: { id: organization.member_ids })
          .order("user_tool_accounts.created_at ASC, user_tool_accounts.id ASC")
          .first

        account&.user
      end

      def find_by_git_email(organization, event_data)
        member_by_email(organization, event_data[:git_author_email])
      end

      def find_by_machine_id(organization, event_data)
        machine_id = event_data[:machine_id]
        return nil unless machine_id.present?

        # Look up previous events from this machine that have user attribution
        recent_event = ToolEvent.where(
          organization_id: organization.id
        ).where.not(user_id: nil)
          .where("metadata->>'machine_id' = ?", machine_id)
          .order(occurred_at: :desc)
          .first

        return nil unless recent_event

        organization.members.find_by(id: recent_event.user_id)
      end

      def find_by_ip_address(organization, event_data)
        ip_address = event_data[:ip_address]
        return nil unless ip_address.present?

        # Only use IP correlation within a short time window (last 24 hours)
        recent_event = ToolEvent.where(
          organization_id: organization.id
        ).where.not(user_id: nil)
          .where("metadata->>'ip_address' = ?", ip_address)
          .where("occurred_at > ?", 24.hours.ago)
          .order(occurred_at: :desc)
          .first

        return nil unless recent_event

        organization.members.find_by(id: recent_event.user_id)
      end

      def extract_event_data(event)
        metadata = event.metadata || {}
        {
          user_id: event.user_id,
          email: metadata["email"].presence || metadata["user_email"],
          tool_name: event.tool_name,
          external_user_id: external_user_id_for(event, metadata),
          git_author_email: metadata["git_author_email"],
          machine_id: metadata["machine_id"],
          ip_address: metadata["ip_address"]
        }
      end

      # For Bedrock events the per-actor identity is the IAM assumed-role ARN in
      # metadata.identity_arn (stamped by AIX-535). Treated as the tool-account external
      # identity so find_by_tool_account binds it once an admin maps UserToolAccount(bedrock_api,
      # arn). Read only when no explicit external_user_id exists; the email step stays ahead so
      # an email-shaped ARN binds via email first. SCM/issue connectors fall back to their own
      # author/assignee ids before the ARN. OpenRouter needs no case (its trace job already
      # stamps external_user_id).
      def external_user_id_for(event, metadata)
        explicit = metadata["external_user_id"] ||
          metadata["github_author_login"] ||
          metadata["bitbucket_author_account_id"] ||
          metadata["assignee_id"] ||
          metadata["jira_assignee_account_id"]
        return explicit if explicit.present?
        # Web-UI commits carry only a noreply email; the login inside it is the identity.
        return Scm::GithubAuthorIdentity.login_from(email: metadata["git_author_email"], login: nil) if event.tool_name == "github"
        return nil unless event.tool_name == "bedrock_api"

        metadata["identity_arn"].presence
      end
    end
  end
end
