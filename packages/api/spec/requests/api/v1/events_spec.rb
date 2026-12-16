# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Api::V1::Events', type: :request do
  let(:user) { create(:user) }
  let(:organization) { create(:organization) }
  let!(:membership) { create(:organization_membership, user: user, organization: organization, role: 'member') }

  let!(:tool_event) do
    create(:tool_event,
           organization: organization,
           user: user,
           tool_name: 'claude_code',
           event_type: 'chat',
           tokens_in: 100,
           tokens_out: 500)
  end

  describe 'GET /api/v1/organizations/:organization_id/events' do
    it 'returns events for the organization' do
      authenticated_get "/api/v1/organizations/#{organization.id}/events",
                        user: user,
                        organization: organization

      expect_success
      expect(json_data).to be_an(Array)
      expect(json_data.first[:id]).to eq(tool_event.id)
    end

    it 'filters by tool_name' do
      create(:tool_event, organization: organization, user: user, tool_name: 'cursor')

      authenticated_get "/api/v1/organizations/#{organization.id}/events",
                        user: user,
                        organization: organization,
                        params: { tool_name: 'claude_code' }

      expect_success
      expect(json_data.length).to eq(1)
      expect(json_data.first[:toolName]).to eq('claude_code')
    end

    it 'filters by event_type' do
      create(:tool_event, organization: organization, user: user, event_type: 'completion')

      authenticated_get "/api/v1/organizations/#{organization.id}/events",
                        user: user,
                        organization: organization,
                        params: { event_type: 'chat' }

      expect_success
      expect(json_data.length).to eq(1)
      expect(json_data.first[:eventType]).to eq('chat')
    end

    it 'filters by project_id=none' do
      project = create(:project, organization: organization)
      project_event = create(:tool_event, organization: organization, user: user, project: project)

      authenticated_get "/api/v1/organizations/#{organization.id}/events",
                        user: user,
                        organization: organization,
                        params: { project_id: 'none' }

      expect_success
      ids = json_data.map { |e| e[:id] }
      expect(ids).to include(tool_event.id)
      expect(ids).not_to include(project_event.id)
    end

    # AIX-445: array-form/whitespace "none" must match the same normalization as
    # StatsController#scoped_events_base, not fall through to a literal UUID lookup.
    it 'filters by project_id=none when sent as an array or with whitespace' do
      project = create(:project, organization: organization)
      project_event = create(:tool_event, organization: organization, user: user, project: project)

      authenticated_get "/api/v1/organizations/#{organization.id}/events",
                        user: user,
                        organization: organization,
                        params: { project_id: [ ' none ' ] }

      expect_success
      ids = json_data.map { |e| e[:id] }
      expect(ids).to include(tool_event.id)
      expect(ids).not_to include(project_event.id)
    end

    it 'includes the source repository on each event' do
      project = create(:project, organization: organization)
      repository = create(:repository, project: project, organization: organization, name: 'widget', full_name: 'acme/widget')
      create(:tool_event, organization: organization, user: user, project: project, repository: repository)

      authenticated_get "/api/v1/organizations/#{organization.id}/events",
                        user: user,
                        organization: organization,
                        params: { repository_id: repository.id }

      expect_success
      expect(json_data.length).to eq(1)
      expect(json_data.first[:repository]).to include(
        id: repository.id, name: 'widget', fullName: 'acme/widget'
      )
    end

    it 'filters by repository_id' do
      project = create(:project, organization: organization)
      repository = create(:repository, project: project, organization: organization)
      repo_event = create(:tool_event, organization: organization, user: user, project: project, repository: repository)

      authenticated_get "/api/v1/organizations/#{organization.id}/events",
                        user: user,
                        organization: organization,
                        params: { repository_id: repository.id }

      expect_success
      ids = json_data.map { |e| e[:id] }
      expect(ids).to eq([ repo_event.id ])
      expect(ids).not_to include(tool_event.id)
    end

    describe 'repository_id=none (FLOW-102)' do
      let(:project) { create(:project, organization: organization) }
      let(:repository) { create(:repository, project: project, organization: organization) }
      let!(:repo_event) { create(:tool_event, organization: organization, user: user, project: project, repository: repository) }
      let!(:null_in_project) { create(:tool_event, organization: organization, user: user, project: project, repository: nil) }

      def fetch(params)
        authenticated_get "/api/v1/organizations/#{organization.id}/events",
                          user: user, organization: organization, params: params
        expect_success
        json_data.map { |e| e[:id] }
      end

      it 'returns only null-repository events (org-wide)' do
        ids = fetch(repository_id: 'none')
        expect(ids).to contain_exactly(tool_event.id, null_in_project.id)
      end

      it 'narrows to the project when combined with project_id' do
        expect(fetch(repository_id: 'none', project_id: project.id)).to contain_exactly(null_in_project.id)
      end

      it 'returns the union for none plus a UUID (comma form)' do
        expect(fetch(repository_id: "none,#{repository.id}")).to contain_exactly(tool_event.id, null_in_project.id, repo_event.id)
      end

      it 'returns the union for the array form' do
        expect(fetch(repository_id: [ 'none', repository.id ])).to contain_exactly(tool_event.id, null_in_project.id, repo_event.id)
      end

      it 'treats whitespace around none as none' do
        expect(fetch(repository_id: ' none ')).to contain_exactly(tool_event.id, null_in_project.id)
      end

      it 'returns 200 with an empty list for a malformed repository_id, not the null-repository events' do
        expect(fetch(repository_id: 'garbage')).to be_empty
        expect(fetch(repository_id: '123')).to be_empty
      end

      it 'drops a malformed token next to none' do
        expect(fetch(repository_id: 'garbage,none')).to contain_exactly(tool_event.id, null_in_project.id)
      end

      it 'ignores a blank repository_id' do
        expect(fetch(repository_id: '')).to contain_exactly(tool_event.id, null_in_project.id, repo_event.id)
      end

      it 'returns an empty list for a repository UUID of another organization' do
        foreign = create(:repository, :local, organization: create(:organization))
        expect(fetch(repository_id: foreign.id)).to be_empty
      end
    end

    # AIX-414: not_none must check audit_logs (Temporal-classified) before metadata fallback
    it 'filters by risk_level=not_none using audit_log association' do
      risky_event = create(:tool_event, organization: organization, user: user, tool_name: 'cursor')
      create(:audit_log, organization: organization, tool_event: risky_event, risk_level: 'high')

      safe_event = create(:tool_event, organization: organization, user: user, tool_name: 'windsurf')
      create(:audit_log, organization: organization, tool_event: safe_event, risk_level: 'none')

      authenticated_get "/api/v1/organizations/#{organization.id}/events",
                        user: user,
                        organization: organization,
                        params: { risk_level: 'not_none' }

      expect_success
      ids = json_data.map { |e| e[:id] }
      expect(ids).to include(risky_event.id)
      expect(ids).not_to include(safe_event.id)
      expect(ids).not_to include(tool_event.id)
    end

    # AIX-414: events with no audit_log fall back to metadata->>'risk_level'
    it 'filters by risk_level=not_none using metadata fallback when no audit_log exists' do
      risky_event = create(:tool_event, organization: organization, user: user,
                           tool_name: 'cursor', metadata: { 'risk_level' => 'medium' })
      clean_event = create(:tool_event, organization: organization, user: user, tool_name: 'windsurf')

      authenticated_get "/api/v1/organizations/#{organization.id}/events",
                        user: user,
                        organization: organization,
                        params: { risk_level: 'not_none' }

      expect_success
      ids = json_data.map { |e| e[:id] }
      expect(ids).to include(risky_event.id)
      expect(ids).not_to include(clean_event.id)
      expect(ids).not_to include(tool_event.id)
    end

    # AIX-414: explicit levels (high/medium/low) must also check audit_logs first
    it 'filters by explicit risk_level using audit_log when available' do
      high_event = create(:tool_event, organization: organization, user: user, tool_name: 'cursor')
      create(:audit_log, organization: organization, tool_event: high_event, risk_level: 'high')

      medium_event = create(:tool_event, organization: organization, user: user, tool_name: 'windsurf')
      create(:audit_log, organization: organization, tool_event: medium_event, risk_level: 'medium')

      authenticated_get "/api/v1/organizations/#{organization.id}/events",
                        user: user,
                        organization: organization,
                        params: { risk_level: 'high' }

      expect_success
      ids = json_data.map { |e| e[:id] }
      expect(ids).to include(high_event.id)
      expect(ids).not_to include(medium_event.id)
      expect(ids).not_to include(tool_event.id)
    end

    # AIX-414: explicit level falls back to metadata when no audit_log exists
    it 'filters by explicit risk_level using metadata fallback when no audit_log exists' do
      meta_high = create(:tool_event, organization: organization, user: user,
                         tool_name: 'cursor', metadata: { 'risk_level' => 'high' })
      meta_low  = create(:tool_event, organization: organization, user: user,
                         tool_name: 'windsurf', metadata: { 'risk_level' => 'low' })

      authenticated_get "/api/v1/organizations/#{organization.id}/events",
                        user: user,
                        organization: organization,
                        params: { risk_level: 'high' }

      expect_success
      ids = json_data.map { |e| e[:id] }
      expect(ids).to include(meta_high.id)
      expect(ids).not_to include(meta_low.id)
    end

    # AIX-414: none must check audit_logs (Temporal-classified) before metadata fallback
    it 'filters by risk_level=none using audit_log association' do
      none_event = create(:tool_event, organization: organization, user: user, tool_name: 'cursor')
      create(:audit_log, organization: organization, tool_event: none_event, risk_level: 'none')

      high_event = create(:tool_event, organization: organization, user: user, tool_name: 'windsurf')
      create(:audit_log, organization: organization, tool_event: high_event, risk_level: 'high')

      authenticated_get "/api/v1/organizations/#{organization.id}/events",
                        user: user,
                        organization: organization,
                        params: { risk_level: 'none' }

      expect_success
      ids = json_data.map { |e| e[:id] }
      expect(ids).to include(none_event.id)
      expect(ids).not_to include(high_event.id)
    end

    # AIX-414: combined none + explicit level must exercise the .or() path
    it 'filters by combined risk_level=high,none returning both high-classified and none-classified events' do
      high_event = create(:tool_event, organization: organization, user: user, tool_name: 'cursor')
      create(:audit_log, organization: organization, tool_event: high_event, risk_level: 'high')

      none_event = create(:tool_event, organization: organization, user: user, tool_name: 'windsurf')
      create(:audit_log, organization: organization, tool_event: none_event, risk_level: 'none')

      medium_event = create(:tool_event, organization: organization, user: user, tool_name: 'github_copilot')
      create(:audit_log, organization: organization, tool_event: medium_event, risk_level: 'medium')

      authenticated_get "/api/v1/organizations/#{organization.id}/events",
                        user: user,
                        organization: organization,
                        params: { risk_level: 'high,none' }

      expect_success
      ids = json_data.map { |e| e[:id] }
      expect(ids).to include(high_event.id)
      expect(ids).to include(none_event.id)
      expect(ids).not_to include(medium_event.id)
    end

    # Risk Alerts drill-down: tool_name + not_none must return the same risky subset
    it 'filters by tool_name and risk_level=not_none together' do
      risky_cursor = create(:tool_event, organization: organization, user: user, tool_name: 'cursor')
      create(:audit_log, organization: organization, tool_event: risky_cursor, risk_level: 'high')

      safe_cursor = create(:tool_event, organization: organization, user: user, tool_name: 'cursor')
      create(:audit_log, organization: organization, tool_event: safe_cursor, risk_level: 'none')

      risky_windsurf = create(:tool_event, organization: organization, user: user, tool_name: 'windsurf')
      create(:audit_log, organization: organization, tool_event: risky_windsurf, risk_level: 'medium')

      authenticated_get "/api/v1/organizations/#{organization.id}/events",
                        user: user,
                        organization: organization,
                        params: { tool_name: 'cursor', risk_level: 'not_none' }

      expect_success
      ids = json_data.map { |e| e[:id] }
      expect(ids).to eq([ risky_cursor.id ])
      expect(json_response[:meta][:total_count]).to eq(1)
    end

    it 'filters by multiple comma-separated event_types' do
      chat_event = create(:tool_event, organization: organization, user: user, event_type: 'chat')
      edit_event = create(:tool_event, organization: organization, user: user, event_type: 'edit')
      commit_event = create(:tool_event, organization: organization, user: user, event_type: 'commit')

      authenticated_get "/api/v1/organizations/#{organization.id}/events",
                        user: user,
                        organization: organization,
                        params: { event_type: 'chat,edit' }

      expect_success
      ids = json_data.map { |e| e[:id] }
      expect(ids).to include(chat_event.id, edit_event.id)
      expect(ids).not_to include(commit_event.id)
    end

    it 'returns 403 for non-members' do
      non_member = create(:user)

      authenticated_get "/api/v1/organizations/#{organization.id}/events",
                        user: non_member,
                        organization: organization

      expect_forbidden
    end

    # PRD US 10 [AMENDED 2026-10-30]: a plain member (PM) sees own events only
    it 'returns only own events to a plain member' do
      other_user = create(:user)
      create(:organization_membership, user: other_user, organization: organization, role: 'member')
      other_event = create(:tool_event, organization: organization, user: other_user, tool_name: 'cursor')
      unattributed = create(:tool_event, organization: organization, user: nil, tool_name: 'cursor')

      authenticated_get "/api/v1/organizations/#{organization.id}/events",
                        user: user,
                        organization: organization

      expect_success
      ids = json_data.map { |e| e[:id] }
      expect(ids).to include(tool_event.id)
      expect(ids).not_to include(other_event.id)
      expect(ids).not_to include(unattributed.id)
    end

    it 'adds events of owned projects for a member who owns a project (PO)' do
      other_user = create(:user)
      create(:organization_membership, user: other_user, organization: organization, role: 'member')
      owned = create(:project, organization: organization)
      create(:project_membership, :owner, user: user, project: owned)
      owned_event = create(:tool_event, organization: organization, user: other_user, project: owned)
      foreign_event = create(:tool_event, organization: organization, user: other_user,
                                          project: create(:project, organization: organization))

      authenticated_get "/api/v1/organizations/#{organization.id}/events", user: user, organization: organization

      expect_success
      ids = json_data.map { |e| e[:id] }
      expect(ids).to contain_exactly(tool_event.id, owned_event.id)
      expect(ids).not_to include(foreign_event.id)
    end

    context 'as a project viewer (V, PRD US 10 [AMENDED 2026-11-09])' do
      let(:project_a) { create(:project, organization: organization) }
      let(:project_b) { create(:project, organization: organization) }
      let(:other_user) { create(:user) }
      let!(:event_a) { create(:tool_event, organization: organization, user: other_user, project: project_a) }
      let!(:event_b) { create(:tool_event, organization: organization, user: other_user, project: project_b) }

      before do
        create(:organization_membership, user: other_user, organization: organization, role: 'member')
        create(:project_membership, :viewer, user: user, project: project_a)
      end

      it 'returns the events of the viewed project only, with the user attribute' do
        authenticated_get "/api/v1/organizations/#{organization.id}/events", user: user, organization: organization

        expect_success
        ids = json_data.map { |e| e[:id] }
        expect(ids).to include(event_a.id)
        expect(ids).not_to include(event_b.id)
        expect(json_data.find { |e| e[:id] == event_a.id }[:user]).to be_present
      end

      it 'returns an empty list for a project_id the viewer cannot view' do
        authenticated_get "/api/v1/organizations/#{organization.id}/events",
                          user: user, organization: organization, params: { project_id: project_b.id }

        expect_success
        expect(json_data).to be_empty
      end

      it 'returns nothing to an org-role viewer without a project-viewer membership' do
        ProjectMembership.where(user: user).delete_all
        membership.update!(role: 'viewer')

        authenticated_get "/api/v1/organizations/#{organization.id}/events", user: user, organization: organization

        expect_success
        expect(json_data).to be_empty
      end

      it 'scopes summary byUser to the viewed project' do
        membership.update!(role: 'viewer') # untracked: no own events either
        authenticated_get "/api/v1/organizations/#{organization.id}/events/summary",
                          user: user, organization: organization

        expect_success
        expect(json_data[:totalEvents]).to eq(1)
        expect(json_data[:byUser].keys.map(&:to_s)).to eq([ other_user.id.to_s ])
      end

      it 'returns eventText for an event of the viewed project' do
        create(:event_text, tool_event_id: event_a.id, occurred_at: event_a.occurred_at, user_text: 'viewed prompt')

        authenticated_get "/api/v1/organizations/#{organization.id}/events/#{event_a.id}",
                          user: user, organization: organization

        expect_success
        expect(json_data[:eventText][:userText]).to eq('viewed prompt')
      end

      it 'refuses an event of a project the viewer cannot view' do
        create(:event_text, tool_event_id: event_b.id, occurred_at: event_b.occurred_at, user_text: 'secret')

        authenticated_get "/api/v1/organizations/#{organization.id}/events/#{event_b.id}",
                          user: user, organization: organization

        expect(response).to have_http_status(:forbidden).or have_http_status(:not_found)
      end

      it 'refuses the project events export (V exports nothing)' do
        authenticated_get "/api/v1/organizations/#{organization.id}/events/export",
                          user: user, organization: organization, params: { project_id: project_a.id }

        expect_forbidden
      end
    end

    context 'as an owner' do
      before { membership.update!(role: 'owner') }

      it 'returns all organization events' do
        other_user = create(:user)
        create(:organization_membership, user: other_user, organization: organization, role: 'member')
        other_event = create(:tool_event, organization: organization, user: other_user, tool_name: 'cursor')

        authenticated_get "/api/v1/organizations/#{organization.id}/events",
                          user: user,
                          organization: organization

        expect_success
        ids = json_data.map { |e| e[:id] }
        expect(ids).to include(tool_event.id, other_event.id)
      end
    end

    context 'sorting' do
      let!(:cheap_event) do
        create(:tool_event, organization: organization, user: user, cost_usd: 0.01, occurred_at: 2.hours.ago)
      end
      let!(:expensive_event) do
        create(:tool_event, organization: organization, user: user, cost_usd: 99.99, occurred_at: 1.hour.ago)
      end

      it 'sorts by cost_usd desc' do
        authenticated_get "/api/v1/organizations/#{organization.id}/events",
                          user: user,
                          organization: organization,
                          params: { sort_by: 'cost_usd', direction: 'desc' }

        expect_success
        ids = json_data.map { |e| e[:id] }
        expensive_index = ids.index(expensive_event.id)
        cheap_index = ids.index(cheap_event.id)
        expect(expensive_index).to be < cheap_index
      end

      it 'sorts by cost_usd asc' do
        authenticated_get "/api/v1/organizations/#{organization.id}/events",
                          user: user,
                          organization: organization,
                          params: { sort_by: 'cost_usd', direction: 'asc' }

        expect_success
        ids = json_data.map { |e| e[:id] }
        cheap_index = ids.index(cheap_event.id)
        expensive_index = ids.index(expensive_event.id)
        expect(cheap_index).to be < expensive_index
      end

      it 'defaults to occurred_at desc when sort_by is omitted' do
        # expensive_event (1.hour.ago) is more recent than cheap_event (2.hours.ago)
        authenticated_get "/api/v1/organizations/#{organization.id}/events",
                          user: user,
                          organization: organization

        expect_success
        ids = json_data.map { |e| e[:id] }
        expensive_index = ids.index(expensive_event.id)
        cheap_index = ids.index(cheap_event.id)
        expect(expensive_index).to be < cheap_index
      end

      it 'ignores unknown sort_by values and falls back to occurred_at desc' do
        authenticated_get "/api/v1/organizations/#{organization.id}/events",
                          user: user,
                          organization: organization,
                          params: { sort_by: "injected_column; DROP TABLE users", direction: 'desc' }

        expect_success
        ids = json_data.map { |e| e[:id] }
        expensive_index = ids.index(expensive_event.id)
        cheap_index = ids.index(cheap_event.id)
        expect(expensive_index).to be < cheap_index
      end

      it 'ignores unknown sort_by values and preserves valid direction (occurred_at asc)' do
        authenticated_get "/api/v1/organizations/#{organization.id}/events",
                          user: user,
                          organization: organization,
                          params: { sort_by: 'not_a_column', direction: 'asc' }

        expect_success
        ids = json_data.map { |e| e[:id] }
        cheap_index = ids.index(cheap_event.id)
        expensive_index = ids.index(expensive_event.id)
        expect(cheap_index).to be < expensive_index
      end

      it 'ignores unknown direction values and falls back to desc' do
        authenticated_get "/api/v1/organizations/#{organization.id}/events",
                          user: user,
                          organization: organization,
                          params: { sort_by: 'cost_usd', direction: 'sideways' }

        expect_success
        ids = json_data.map { |e| e[:id] }
        expect(ids.first).to eq(expensive_event.id)
      end

      it 'accepts tool_name as sort_by without error' do
        authenticated_get "/api/v1/organizations/#{organization.id}/events",
                          user: user,
                          organization: organization,
                          params: { sort_by: 'tool_name', direction: 'asc' }

        expect_success
        expect(json_data).to be_an(Array)
      end

      it 'sorts by risk_level severity in desc order' do
        low_event = create(:tool_event, organization: organization, user: user, metadata: { "risk_level" => "low" })
        high_event = create(:tool_event, organization: organization, user: user, metadata: { "risk_level" => "high" })
        critical_event = create(:tool_event, organization: organization, user: user, metadata: { "risk_level" => "critical" })
        none_event = create(:tool_event, organization: organization, user: user, metadata: {})

        authenticated_get "/api/v1/organizations/#{organization.id}/events",
                          user: user,
                          organization: organization,
                          params: { sort_by: 'risk_level', direction: 'desc' }

        expect_success
        ids = json_data.map { |e| e[:id] }

        expect(ids.index(critical_event.id)).to be < ids.index(high_event.id)
        expect(ids.index(high_event.id)).to be < ids.index(low_event.id)
        expect(ids.index(low_event.id)).to be < ids.index(none_event.id)
      end

      it 'sorts null cost_usd last when sorting desc (treated as lowest value)' do
        null_cost_event = create(:tool_event, organization: organization, user: user, cost_usd: nil)

        authenticated_get "/api/v1/organizations/#{organization.id}/events",
                          user: user,
                          organization: organization,
                          params: { sort_by: 'cost_usd', direction: 'desc' }

        expect_success
        ids = json_data.map { |e| e[:id] }
        expect(ids.last).to eq(null_cost_event.id)
      end

      it 'sorts null cost_usd first when sorting asc (treated as lowest value)' do
        null_cost_event = create(:tool_event, organization: organization, user: user, cost_usd: nil)

        authenticated_get "/api/v1/organizations/#{organization.id}/events",
                          user: user,
                          organization: organization,
                          params: { sort_by: 'cost_usd', direction: 'asc' }

        expect_success
        ids = json_data.map { |e| e[:id] }
        expect(ids.first).to eq(null_cost_event.id)
      end

      it 'sorts null tokens_in last when sorting desc (treated as lowest value)' do
        null_tokens_event = create(:tool_event, organization: organization, user: user, tokens_in: nil)

        authenticated_get "/api/v1/organizations/#{organization.id}/events",
                          user: user,
                          organization: organization,
                          params: { sort_by: 'tokens_in', direction: 'desc' }

        expect_success
        ids = json_data.map { |e| e[:id] }
        expect(ids.last).to eq(null_tokens_event.id)
      end

      it 'sorts null tokens_in first when sorting asc (treated as lowest value)' do
        null_tokens_event = create(:tool_event, organization: organization, user: user, tokens_in: nil)

        authenticated_get "/api/v1/organizations/#{organization.id}/events",
                          user: user,
                          organization: organization,
                          params: { sort_by: 'tokens_in', direction: 'asc' }

        expect_success
        ids = json_data.map { |e| e[:id] }
        expect(ids.first).to eq(null_tokens_event.id)
      end

      it 'keeps global sort order consistent across pagination' do
        bulk_events = Array.new(30) do |i|
          create(:tool_event,
                 organization: organization,
                 user: user,
                 cost_usd: 1000 + i,
                 occurred_at: (i + 1).minutes.ago)
        end
        expected_ids = bulk_events.sort_by { |event| -event.cost_usd.to_f }.map(&:id)

        authenticated_get "/api/v1/organizations/#{organization.id}/events",
                          user: user,
                          organization: organization,
                          params: { sort_by: 'cost_usd', direction: 'desc', page: 1, per_page: 10 }

        expect_success
        page_one_ids = json_data.map { |e| e[:id] }
        expect(page_one_ids).to eq(expected_ids.first(10))

        authenticated_get "/api/v1/organizations/#{organization.id}/events",
                          user: user,
                          organization: organization,
                          params: { sort_by: 'cost_usd', direction: 'desc', page: 2, per_page: 10 }

        expect_success
        page_two_ids = json_data.map { |e| e[:id] }
        expect(page_two_ids).to eq(expected_ids.slice(10, 10))
        expect(page_two_ids & page_one_ids).to be_empty
      end
    end
  end

  describe 'GET /api/v1/organizations/:organization_id/events/:id' do
    it 'returns the event details' do
      authenticated_get "/api/v1/organizations/#{organization.id}/events/#{tool_event.id}",
                        user: user,
                        organization: organization

      expect_success
      expect(json_data[:id]).to eq(tool_event.id)
      expect(json_data[:inputTokens]).to eq(100)
      expect(json_data[:outputTokens]).to eq(500)
    end

    it "returns attribution 'user' for user-generated events" do
      authenticated_get "/api/v1/organizations/#{organization.id}/events/#{tool_event.id}",
                        user: user,
                        organization: organization

      expect_success
      expect(json_data[:attribution]).to eq("user")
    end

    it "returns a reconciled org event (attribution 'pooled') to an owner" do
      membership.update!(role: 'owner')
      org_event = create(:tool_event,
                         organization: organization,
                         user: nil,
                         metadata: { "reconciled" => true })

      authenticated_get "/api/v1/organizations/#{organization.id}/events/#{org_event.id}",
                        user: user,
                        organization: organization

      expect_success
      expect(json_data[:id]).to eq(org_event.id)
      expect(json_data[:attribution]).to eq("pooled")
    end

    it "returns attribution 'organization' for reconciled events with an unmapped key when requested by an owner" do
      membership.update!(role: "owner")
      org_event = create(:tool_event,
                         organization: organization,
                         user: nil,
                         metadata: { "reconciled" => true, "external_user_id" => "apikey_xyz789" })

      authenticated_get "/api/v1/organizations/#{organization.id}/events/#{org_event.id}",
                        user: user,
                        organization: organization

      expect_success
      expect(json_data[:attribution]).to eq("organization")
    end

    it "returns jiraTicket, prNumber, prUrl and branch from metadata (AIX-261)" do
      enriched = create(:tool_event,
                        organization: organization,
                        user: user,
                        event_type: 'commit',
                        metadata: {
                          'jira_ticket' => 'AIX-157',
                          'pr_number' => 42,
                          'pr_url' => 'https://github.com/acme/demo/pull/42',
                          'branch_name' => 'feature/AIX-157-foo'
                        })

      authenticated_get "/api/v1/organizations/#{organization.id}/events/#{enriched.id}",
                        user: user,
                        organization: organization

      expect_success
      expect(json_data[:jiraTicket]).to eq('AIX-157')
      expect(json_data[:prNumber]).to eq(42)
      expect(json_data[:prUrl]).to eq('https://github.com/acme/demo/pull/42')
      expect(json_data[:branch]).to eq('feature/AIX-157-foo')
    end

    it "returns null enrichment fields when metadata has none (AIX-261)" do
      authenticated_get "/api/v1/organizations/#{organization.id}/events/#{tool_event.id}",
                        user: user,
                        organization: organization

      expect_success
      expect(json_data).to have_key(:jiraTicket)
      expect(json_data[:jiraTicket]).to be_nil
      expect(json_data[:prNumber]).to be_nil
      expect(json_data[:prUrl]).to be_nil
      expect(json_data[:branch]).to be_nil
    end

    it "prefers the branch key over branch_name (AIX-261)" do
      enriched = create(:tool_event,
                        organization: organization,
                        user: user,
                        metadata: { 'branch' => 'main', 'branch_name' => 'feature/x' })

      authenticated_get "/api/v1/organizations/#{organization.id}/events/#{enriched.id}",
                        user: user,
                        organization: organization

      expect_success
      expect(json_data[:branch]).to eq('main')
    end

    it "falls back to workspace_name for project when no project is assigned" do
      ws_event = create(:tool_event,
                        organization: organization,
                        user: user,
                        project: nil,
                        metadata: { "workspace_name" => "engineering-team" })

      authenticated_get "/api/v1/organizations/#{organization.id}/events/#{ws_event.id}",
                        user: user,
                        organization: organization

      expect_success
      expect(json_data[:project][:name]).to eq("engineering-team")
      expect(json_data[:project][:id]).to be_nil
    end

    it "returns project with id and slug when project is assigned" do
      project = create(:project, organization: organization)
      project_event = create(:tool_event,
                             organization: organization,
                             user: user,
                             project: project)

      authenticated_get "/api/v1/organizations/#{organization.id}/events/#{project_event.id}",
                        user: user,
                        organization: organization

      expect_success
      expect(json_data[:project][:id]).to eq(project.id)
      expect(json_data[:project][:name]).to eq(project.name)
      expect(json_data[:project][:slug]).to eq(project.slug)
    end

    it 'refuses a colleague\'s event to a plain member (PM)' do
      other_user = create(:user)
      create(:organization_membership, user: other_user, organization: organization, role: 'member')
      other_event = create(:tool_event, organization: organization, user: other_user, tool_name: 'cursor')

      authenticated_get "/api/v1/organizations/#{organization.id}/events/#{other_event.id}",
                        user: user,
                        organization: organization

      expect_forbidden
    end

    it 'returns 404 for non-existent event' do
      authenticated_get "/api/v1/organizations/#{organization.id}/events/nonexistent",
                        user: user,
                        organization: organization

      expect_not_found
    end

    context 'eventText (owner-only prompt text, AIX-264)' do
      let!(:event_text) do
        create(:event_text,
               tool_event_id: tool_event.id,
               occurred_at: tool_event.occurred_at,
               user_text: 'reverse a linked list',
               assistant_text: 'here is how')
      end

      it 'returns eventText for an owner' do
        membership.update!(role: 'owner')

        authenticated_get "/api/v1/organizations/#{organization.id}/events/#{tool_event.id}",
                          user: user,
                          organization: organization

        expect_success
        expect(json_data).to have_key(:eventText)
        expect(json_data[:eventText][:userText]).to eq('reverse a linked list')
        expect(json_data[:eventText][:assistantText]).to eq('here is how')
      end

      it 'omits eventText for a member viewing their own event' do
        authenticated_get "/api/v1/organizations/#{organization.id}/events/#{tool_event.id}",
                          user: user,
                          organization: organization

        expect_success
        expect(json_data).not_to have_key(:eventText)
      end

      it 'returns eventText to a project owner (PO) for an event of an owned project' do
        project = create(:project, organization: organization)
        create(:project_membership, :owner, user: user, project: project)
        tool_event.update!(project: project)

        authenticated_get "/api/v1/organizations/#{organization.id}/events/#{tool_event.id}",
                          user: user, organization: organization

        expect_success
        expect(json_data[:eventText][:userText]).to eq('reverse a linked list')
      end

      it 'omits eventText for a PO viewing their own event in a project they do not own' do
        project = create(:project, organization: organization)
        create(:project_membership, :owner, user: user, project: create(:project, organization: organization))
        tool_event.update!(project: project)

        authenticated_get "/api/v1/organizations/#{organization.id}/events/#{tool_event.id}",
                          user: user, organization: organization

        expect_success
        expect(json_data).not_to have_key(:eventText)
      end

      it 'returns eventText as null for an owner when no captured text exists' do
        membership.update!(role: 'owner')
        other_event = create(:tool_event, organization: organization, user: user, tool_name: 'cursor')

        authenticated_get "/api/v1/organizations/#{organization.id}/events/#{other_event.id}",
                          user: user,
                          organization: organization

        expect_success
        expect(json_data).to have_key(:eventText)
        expect(json_data[:eventText]).to be_nil
      end
    end
  end

  describe 'GET /api/v1/organizations/:organization_id/events/summary' do
    it 'returns summary statistics' do
      authenticated_get "/api/v1/organizations/#{organization.id}/events/summary",
                        user: user,
                        organization: organization

      expect_success
      expect(json_data[:totalEvents]).to eq(1)
      expect(json_data[:totalTokensIn]).to eq(100)
      expect(json_data[:totalTokensOut]).to eq(500)
    end

    it 'scopes totals and byUser to the caller for a plain member (no name leak)' do
      other_user = create(:user)
      create(:organization_membership, user: other_user, organization: organization, role: 'member')
      create(:tool_event, organization: organization, user: other_user)

      authenticated_get "/api/v1/organizations/#{organization.id}/events/summary",
                        user: user, organization: organization

      expect_success
      expect(json_data[:totalEvents]).to eq(1)
      keys = json_data[:byUser].keys.map(&:to_s)
      expect(keys).not_to include(other_user.id.to_s)
    end

    it 'exposes the effective export row limit' do
      stub_const("Api::V1::EventsController::EXPORT_HARD_CAP", 1234)

      authenticated_get "/api/v1/organizations/#{organization.id}/events/summary",
                        user: user,
                        organization: organization

      expect_success
      expect(json_data[:exportMaxRows]).to eq(1234)
    end
  end

  describe 'single-project author masking (AIX-861)' do
    let(:org_owner) { create(:user) }
    let!(:org_owner_membership) { create(:organization_membership, user: org_owner, organization: organization, role: 'owner') }
    let(:project) { create(:project, organization: organization, owner: nil) }
    let(:contributor) { create(:user) }
    let(:non_contributor) { create(:user) }
    let!(:contributor_org) { create(:organization_membership, user: contributor, organization: organization, role: 'member') }
    let!(:non_contributor_org) { create(:organization_membership, user: non_contributor, organization: organization, role: 'member') }
    let!(:contributor_membership) { create(:project_membership, user: contributor, project: project, role: 'member') }

    let!(:contributor_event) do
      create(:tool_event, organization: organization, project: project, user: contributor,
                          tool_name: 'cursor', occurred_at: 1.hour.ago)
    end
    let!(:non_contributor_event) do
      create(:tool_event, organization: organization, project: project, user: non_contributor,
                          tool_name: 'cursor', occurred_at: 2.hours.ago)
    end

    describe 'GET /events?project_id=:id (list)' do
      it 'masks the non-contributor author as Unattributed and keeps contributors named' do
        authenticated_get "/api/v1/organizations/#{organization.id}/events",
                          user: org_owner, organization: organization, params: { project_id: project.id }

        expect_success
        nc_row = json_data.find { |e| e[:id] == non_contributor_event.id }
        expect(nc_row[:user]).to be_nil
        expect(nc_row[:attribution]).to eq('unattributed')

        c_row = json_data.find { |e| e[:id] == contributor_event.id }
        expect(c_row[:user]).to be_present
        expect(c_row[:attribution]).to eq('user')
      end

      it 'does not mask authors in the org-wide view (no project_id)' do
        authenticated_get "/api/v1/organizations/#{organization.id}/events",
                          user: org_owner, organization: organization

        expect_success
        nc_row = json_data.find { |e| e[:id] == non_contributor_event.id }
        expect(nc_row[:user]).to be_present
        expect(nc_row[:attribution]).to eq('user')
      end
    end

    describe 'GET /events/:id (detail)' do
      it 'masks the non-contributor author when scoped to its project' do
        authenticated_get "/api/v1/organizations/#{organization.id}/events/#{non_contributor_event.id}",
                          user: org_owner, organization: organization, params: { project_id: project.id }

        expect_success
        expect(json_data[:user]).to be_nil
        expect(json_data[:attribution]).to eq('unattributed')
      end
    end

    describe 'GET /events/summary?project_id=:id (byUser)' do
      it 'folds the non-contributor count under an unattributed bucket' do
        authenticated_get "/api/v1/organizations/#{organization.id}/events/summary",
                          user: org_owner, organization: organization, params: { project_id: project.id }

        expect_success
        by_user = json_data[:byUser]
        expect(by_user[contributor.id.to_sym] || by_user[contributor.id]).to eq(1)
        expect(by_user[:unattributed] || by_user['unattributed']).to eq(1)
        expect(by_user.key?(non_contributor.id.to_sym) || by_user.key?(non_contributor.id)).to be(false)
      end
    end
  end

  describe 'GET /api/v1/organizations/:organization_id/events/unattributed' do
    let(:admin) { create(:user) }
    let!(:admin_membership) { create(:organization_membership, user: admin, organization: organization, role: 'owner') }

    it 'returns events without user attribution for an admin' do
      unattributed_event = create(:tool_event, organization: organization, user: nil)

      authenticated_get "/api/v1/organizations/#{organization.id}/events/unattributed",
                        user: admin,
                        organization: organization

      expect_success
      expect(json_data.map { |e| e[:id] }).to include(unattributed_event.id)
      expect(json_data.map { |e| e[:id] }).not_to include(tool_event.id)
    end

    it 'returns 403 for a plain member' do
      authenticated_get "/api/v1/organizations/#{organization.id}/events/unattributed",
                        user: user,
                        organization: organization

      expect_forbidden
    end

    it 'includes correlation_method and correlation_confidence from metadata' do
      unattributed_event = create(:tool_event,
                                  organization: organization,
                                  user: nil,
                                  metadata: { "correlation_method" => "machine_id", "correlation_confidence" => 0.7 })

      authenticated_get "/api/v1/organizations/#{organization.id}/events/unattributed",
                        user: admin,
                        organization: organization

      expect_success
      event_data = json_data.find { |e| e[:id] == unattributed_event.id }
      expect(event_data[:correlationMethod]).to eq("machine_id")
      expect(event_data[:correlationConfidence]).to eq(0.7)
    end

    it 'filters by min_confidence' do
      low_confidence = create(:tool_event, organization: organization, user: nil,
                              metadata: { "correlation_confidence" => 0.5 })
      high_confidence = create(:tool_event, organization: organization, user: nil,
                               metadata: { "correlation_confidence" => 0.85 })

      authenticated_get "/api/v1/organizations/#{organization.id}/events/unattributed",
                        user: admin,
                        organization: organization,
                        params: { min_confidence: 0.8 }

      expect_success
      ids = json_data.map { |e| e[:id] }
      expect(ids).to include(high_confidence.id)
      expect(ids).not_to include(low_confidence.id)
    end

    it 'returns a suggestedUser when the event carries a candidate_user_id' do
      candidate_event = create(:tool_event, organization: organization, user: nil,
                               metadata: { "candidate_user_id" => user.id.to_s,
                                          "correlation_method" => "ip_address",
                                          "correlation_confidence" => 0.5 })

      authenticated_get "/api/v1/organizations/#{organization.id}/events/unattributed",
                        user: admin,
                        organization: organization

      expect_success
      event_data = json_data.find { |e| e[:id] == candidate_event.id }
      expect(event_data[:suggestedUser]).to include(id: user.id, email: user.email)
    end
  end

  describe 'POST /api/v1/organizations/:organization_id/events/:id/attribute' do
    let(:admin) { create(:user) }
    let!(:admin_membership) { create(:organization_membership, user: admin, organization: organization, role: 'owner') }
    let!(:unattributed_event) { create(:tool_event, organization: organization, user: nil) }

    it 'assigns the event to a user when called by an admin' do
      authenticated_post "/api/v1/organizations/#{organization.id}/events/#{unattributed_event.id}/attribute",
                         user: admin,
                         organization: organization,
                         params: { user_id: user.id }

      expect_success
      unattributed_event.reload
      expect(unattributed_event.user_id).to eq(user.id)
      expect(unattributed_event.metadata["correlation_method"]).to eq("manual")
      expect(unattributed_event.metadata["correlation_confidence"]).to eq(1.0)
    end

    it 'returns the updated event in the response' do
      authenticated_post "/api/v1/organizations/#{organization.id}/events/#{unattributed_event.id}/attribute",
                         user: admin,
                         organization: organization,
                         params: { user_id: user.id }

      expect_success
      expect(json_data[:id]).to eq(unattributed_event.id)
      expect(json_data[:correlationMethod]).to eq("manual")
      expect(json_data[:correlationConfidence]).to eq(1.0)
    end

    it 'returns 403 for a non-admin member' do
      authenticated_post "/api/v1/organizations/#{organization.id}/events/#{unattributed_event.id}/attribute",
                         user: user,
                         organization: organization,
                         params: { user_id: user.id }

      expect_forbidden
    end

    it 'returns 404 when user_id is not a member of the organization' do
      outsider = create(:user)

      authenticated_post "/api/v1/organizations/#{organization.id}/events/#{unattributed_event.id}/attribute",
                         user: admin,
                         organization: organization,
                         params: { user_id: outsider.id }

      expect_not_found
    end

    it 'returns 422 when event is already attributed' do
      attributed_event = create(:tool_event, organization: organization, user: user)

      authenticated_post "/api/v1/organizations/#{organization.id}/events/#{attributed_event.id}/attribute",
                         user: admin,
                         organization: organization,
                         params: { user_id: user.id }

      expect(response).to have_http_status(:unprocessable_content)
    end
  end

  describe 'POST /api/v1/organizations/:organization_id/events/attribute_bulk' do
    let(:admin) { create(:user) }
    let!(:admin_membership) { create(:organization_membership, user: admin, organization: organization, role: 'owner') }
    let!(:unattributed_events) { create_list(:tool_event, 3, organization: organization, user: nil) }

    def bulk_attribute_path
      "/api/v1/organizations/#{organization.id}/events/attribute_bulk"
    end

    it 'attributes multiple events to a user' do
      ids = unattributed_events.map(&:id)

      authenticated_post bulk_attribute_path,
                         user: admin,
                         organization: organization,
                         params: { event_ids: ids, user_id: user.id }

      expect_success
      expect(json_data[:updated]).to eq(3)

      unattributed_events.each do |ev|
        ev.reload
        expect(ev.user_id).to eq(user.id)
        expect(ev.metadata["correlation_method"]).to eq("manual")
      end
    end

    it 'silently ignores event_ids beyond the 500 limit' do
      # Build a 502-element list: 3 real IDs at the front, then 499 fake UUIDs.
      # After first(500), the last 2 fake UUIDs are dropped. The 497 fake UUIDs
      # in positions 3-499 cause a count mismatch → 422, proving the slice happened.
      padded_ids = unattributed_events.map(&:id) +
                   Array.new(499) { SecureRandom.uuid }   # 502 total
      extra_id   = SecureRandom.uuid

      authenticated_post bulk_attribute_path,
                         user: admin,
                         organization: organization,
                         params: { event_ids: padded_ids + [ extra_id ], user_id: user.id }

      # Count mismatch because fake UUIDs in positions 3–499 don't exist in the org.
      # The key is the extra_id (position 502) was silently dropped before the DB check.
      expect(response).to have_http_status(:unprocessable_content)
      unattributed_events.each { |ev| expect(ev.reload.user_id).to be_nil }
    end

    it 'skips already-attributed events and returns updated count' do
      attributed = create(:tool_event, organization: organization, user: user)
      mixed_ids  = unattributed_events.map(&:id) + [ attributed.id ]

      authenticated_post bulk_attribute_path,
                         user: admin,
                         organization: organization,
                         params: { event_ids: mixed_ids, user_id: user.id }

      expect_success
      expect(json_data[:updated]).to eq(3)   # only the 3 unattributed ones
      expect(attributed.reload.user_id).to eq(user.id)   # unchanged (already attributed)
    end

    it 'returns 403 for a non-admin member' do
      authenticated_post bulk_attribute_path,
                         user: user,
                         organization: organization,
                         params: { event_ids: unattributed_events.map(&:id), user_id: user.id }

      expect_forbidden
    end

    it 'returns 422 when any event_id does not belong to the organization' do
      other_org = create(:organization)
      foreign_event = create(:tool_event, organization: other_org, user: nil)

      authenticated_post bulk_attribute_path,
                         user: admin,
                         organization: organization,
                         params: { event_ids: [ foreign_event.id ], user_id: user.id }

      expect(response).to have_http_status(:unprocessable_content)
    end

    it 'returns 404 when user_id is not a member of the organization' do
      outsider = create(:user)

      authenticated_post bulk_attribute_path,
                         user: admin,
                         organization: organization,
                         params: { event_ids: unattributed_events.map(&:id), user_id: outsider.id }

      expect_not_found
    end
  end

  describe 'GET /api/v1/organizations/:organization_id/events/:id/audit_trail' do
    it 'returns the audit trail for an event' do
      audit_log = create(:audit_log, tool_event: tool_event, organization: organization)

      authenticated_get "/api/v1/organizations/#{organization.id}/events/#{tool_event.id}/audit_trail",
                        user: user,
                        organization: organization

      expect_success
      expect(json_data[:id]).to eq(audit_log.id)
    end

    it 'returns null data when no audit trail exists' do
      authenticated_get "/api/v1/organizations/#{organization.id}/events/#{tool_event.id}/audit_trail",
                        user: user,
                        organization: organization

      expect_success
      expect(json_data).to be_nil
    end
  end

  describe 'GET /api/v1/organizations/:organization_id/events/export' do
    let(:other_user) { create(:user) }
    let!(:own_event) do
      create(:tool_event,
             organization: organization,
             user: user,
             tool_name: "claude_code",
             cost_usd: 0.005,
             occurred_at: 1.hour.ago)
    end
    let!(:other_event) do
      create(:tool_event,
             organization: organization,
             user: other_user,
             tool_name: "cursor",
             cost_usd: 0.005,
             occurred_at: 2.hours.ago)
    end

    def export_path(params = {})
      "/api/v1/organizations/#{organization.id}/events/export"
    end

    # AIX-847: every export is a Sidekiq job. Run the job synchronously in-process (no
    # global Sidekiq::Testing mode) and fetch the CSV from the download endpoint so
    # `response` holds the CSV, or the first non-202 response (403/404/422). Needs Redis.
    def authenticated_export_csv(path, user:, organization:, params: {})
      allow(ToolEventExportJob).to receive(:perform_async) do |*args|
        ToolEventExportJob.new.tap { |j| j.jid = SecureRandom.hex(12) }.tap { |j| j.perform(*args) }.jid
      end

      authenticated_get path, user: user, organization: organization, params: params
      return unless response.status == 202

      authenticated_get "/api/v1/organizations/#{organization.id}/event_export_jobs/#{json_response[:job_id]}/download",
                        user: user, organization: organization
    end

    # Column header row (after optional "Applied filters" preamble rows).
    def csv_table_header_line(body)
      body.each_line.map(&:chomp).find { |line| line.start_with?("occurred_at") }
    end

    context "as a member" do
      it "returns 403 for a plain org member" do
        authenticated_export_csv export_path, user: user, organization: organization

        expect_forbidden
      end
    end

    context "authorization gating (AIX-853)" do
      let(:plain_member) { create(:user) }
      let(:project_owner_user) { create(:user) }
      let(:the_project) { create(:project, organization: organization, owner: nil) }
      let!(:plain_member_org_membership) { create(:organization_membership, user: plain_member, organization: organization) }
      let!(:project_owner_org_membership) { create(:organization_membership, user: project_owner_user, organization: organization) }
      let!(:project_owner_project_membership) { create(:project_membership, user: project_owner_user, project: the_project, role: 'owner') }

      it 'returns 403 for a plain org member (no project_id)' do
        authenticated_export_csv export_path, user: plain_member, organization: organization

        expect_forbidden
      end

      it 'returns 403 or 404 for a plain org member even with a project_id' do
        authenticated_export_csv export_path, user: plain_member, organization: organization,
                          params: { project_id: the_project.id }

        expect(response).to have_http_status(:forbidden).or have_http_status(:not_found)
      end

      it 'allows a project owner to export with a matching project_id' do
        authenticated_export_csv export_path, user: project_owner_user, organization: organization,
                          params: { project_id: the_project.id }

        expect(response).to have_http_status(:ok).or have_http_status(:accepted)
      end

      it 'returns 403 for a project owner attempting org-level export (no project_id)' do
        authenticated_export_csv export_path, user: project_owner_user, organization: organization

        expect_forbidden
      end
    end

    context "as an owner" do
      before { membership.update!(role: "owner") }

      it "returns all org events" do
        authenticated_export_csv export_path, user: user, organization: organization

        expect(response.body).to include("claude_code")
        expect(response.body).to include("cursor")
      end

      it "includes user_email in the header row" do
        authenticated_export_csv export_path, user: user, organization: organization

        header_row = csv_table_header_line(response.body)
        expect(header_row).to include("user_email")
      end

      it "does not include model or session_id columns" do
        authenticated_export_csv export_path, user: user, organization: organization

        header_row = csv_table_header_line(response.body)
        expect(header_row).not_to include("model")
        expect(header_row).not_to include("session_id")
      end
    end

    context "filter params" do
      before { membership.update!(role: "owner") }

      it "includes Applied filters preamble rows when query params are present" do
        authenticated_export_csv export_path, user: user, organization: organization,
                          params: { tool_name: "claude_code", risk_level: "high" }

        lines = response.body.each_line.map(&:chomp).reject(&:empty?)
        title_idx = lines.index("Applied filters")
        expect(title_idx).to be_present
        expect(lines[title_idx + 1]).to eq("Tool: claude_code")
        expect(lines[title_idx + 2]).to eq("Risk level: high")
        expect(csv_table_header_line(response.body)).to start_with("occurred_at")
      end

      context "with repository_id (FLOW-102)" do
        let(:project) { create(:project, organization: organization) }
        let(:repository) { create(:repository, project: project, organization: organization, full_name: "acme/widget") }
        let!(:repo_event) do
          create(:tool_event, organization: organization, user: user, project: project,
                              repository: repository, tool_name: "windsurf", occurred_at: 3.hours.ago)
        end

        # develop returns the CSV inline; staging (AIX-847) queues a job and answers 202.
        # Run the job in-process and fetch the CSV so the example holds on both bases.
        def flow102_export_csv(path, user:, organization:, params: {})
          allow(ToolEventExportJob).to receive(:perform_async) do |*args|
            ToolEventExportJob.new.tap { |j| j.jid = SecureRandom.hex(12) }.tap { |j| j.perform(*args) }.jid
          end

          authenticated_get path, user: user, organization: organization, params: params
          return unless response.status == 202

          authenticated_get "/api/v1/organizations/#{organization.id}/event_export_jobs/#{json_response[:job_id]}/download",
                            user: user, organization: organization
        end

        it "exports only null-repository rows and prints Repository: No repository" do
          flow102_export_csv export_path, user: user, organization: organization,
                          params: { repository_id: "none" }

          expect(response.body).to include("Repository: No repository")
          expect(response.body).to include("claude_code")
          expect(response.body).not_to include("windsurf")
        end

        it "prints the repository name and applies the array form to rows and summary" do
          flow102_export_csv export_path, user: user, organization: organization,
                          params: { repository_id: [ repository.id ] }

          expect(response.body).to include("Repository: acme/widget")
          expect(response.body).to include("windsurf")
          expect(response.body).not_to include("claude_code")
        end

        it "prints both labels for the union" do
          flow102_export_csv export_path, user: user, organization: organization,
                          params: { repository_id: [ "none", repository.id ] }

          expect(response.body).to include("Repository: No repository, acme/widget")
          expect(response.body).to include("windsurf")
          expect(response.body).to include("claude_code")
        end
      end

      it "respects tool_name filter" do
        authenticated_export_csv export_path, user: user, organization: organization,
                          params: { tool_name: "claude_code" }

        expect(response.body).to     include("claude_code")
        expect(response.body).not_to include("cursor")
      end

      it "respects risk_level filter (high)" do
        create(:tool_event,
               organization: organization,
               user: user,
               tool_name: "windsurf",
               metadata: { "risk_level" => "high" },
               occurred_at: 30.minutes.ago)

        authenticated_export_csv export_path, user: user, organization: organization,
                          params: { risk_level: "high" }

        expect(response.body).to     include("windsurf")
        expect(response.body).not_to include("claude_code")
      end

      it "respects risk_level filter (critical)" do
        create(:tool_event,
               organization: organization,
               user: user,
               tool_name: "windsurf",
               metadata: { "risk_level" => "critical" },
               occurred_at: 30.minutes.ago)

        authenticated_export_csv export_path, user: user, organization: organization,
                          params: { risk_level: "critical" }

        expect(response.body).to     include("windsurf")
        expect(response.body).not_to include("claude_code")
      end

      it "respects event_type filter" do
        create(:tool_event, organization: organization, user: user, event_type: 'chat',   tool_name: 'claude_code')
        create(:tool_event, organization: organization, user: user, event_type: 'edit',   tool_name: 'claude_code')

        authenticated_export_csv export_path, user: user, organization: organization,
                          params: { event_type: 'chat' }

        # CSV columns: occurred_at,tool_name,event_type,... — no id column
        expect(response.body).to     include(",chat,")
        expect(response.body).not_to include(",edit,")
      end

      it "respects multi-value event_type filter" do
        create(:tool_event, organization: organization, user: user, event_type: 'chat',   tool_name: 'claude_code')
        create(:tool_event, organization: organization, user: user, event_type: 'commit', tool_name: 'claude_code')
        create(:tool_event, organization: organization, user: user, event_type: 'edit',   tool_name: 'claude_code')

        authenticated_export_csv export_path, user: user, organization: organization,
                          params: { event_type: 'chat,commit' }

        expect(response.body).to     include(",chat,")
        expect(response.body).to     include(",commit,")
        expect(response.body).not_to include(",edit,")
      end

      it "respects date range filter" do
        old_event = create(:tool_event,
                           organization: organization,
                           user: user,
                           tool_name: "github_copilot",
                           occurred_at: 10.days.ago)

        authenticated_export_csv export_path, user: user, organization: organization,
                          params: { start_date: 3.days.ago.iso8601 }

        expect(response.body).to     include("claude_code")
        expect(response.body).not_to include("github_copilot")
      end

      it "includes events through the end calendar day of end_date" do
        day = Time.zone.today
        create(:tool_event,
               organization: organization,
               user: user,
               tool_name: "cursor",
               cost_usd: 0.005,
               occurred_at: day.beginning_of_day + 23.hours)

        authenticated_export_csv export_path, user: user, organization: organization,
                          params: {
                            start_date: (day - 1.day).to_date.iso8601,
                            end_date: day.to_date.iso8601
                          }

        expect(response.body).to include("cursor")
      end
    end

    it "returns 403 for non-members" do
      non_member = create(:user)

      authenticated_export_csv export_path, user: non_member, organization: organization

      expect_forbidden
    end

    context "async export" do
      before { membership.update!(role: "owner") }

      it "returns 202, a job_id and a Link header" do
        allow(ToolEventExportJob).to receive(:perform_async).and_return("fake-job-id")

        authenticated_get export_path, user: user, organization: organization

        expect(response).to have_http_status(:accepted)
        expect(json_response[:job_id]).to eq("fake-job-id")
        expect(response.headers["Link"]).to include("fake-job-id")
      end

      it "enqueues the export job with Sidekiq-safe (plain Hash) filter args" do
        expect(ToolEventExportJob).to receive(:perform_async) do |filters, *_rest|
          expect(filters.class).to eq(Hash)
          "fake-job-id"
        end

        authenticated_get export_path, user: user, organization: organization,
                                       params: { sort_by: "occurred_at", direction: "desc", tz: "Europe/Belgrade" }

        expect(response).to have_http_status(:accepted)
      end

      it "routes the job to the single-threaded tool_event_exports queue" do
        expect(ToolEventExportJob.get_sidekiq_options["queue"]).to eq("tool_event_exports")
      end
    end

    context "hard row cap" do
      before do
        membership.update!(role: "owner")
        stub_const("Api::V1::EventsController::EXPORT_HARD_CAP", 2)
        create(:tool_event, organization: organization, user: user, tool_name: "cursor")
      end

      it "returns 422 with a clear message and does not enqueue when over the cap" do
        expect(ToolEventExportJob).not_to receive(:perform_async)

        authenticated_get export_path, user: user, organization: organization

        expect(response).to have_http_status(:unprocessable_content)
        expect(json_response[:error]).to eq("export_limit_exceeded")
        expect(json_response[:limit]).to eq(2)
        expect(json_response[:message]).to include("Narrow the date range or add filters")
      end

      it "accepts an export that is narrowed under the cap by filters" do
        allow(ToolEventExportJob).to receive(:perform_async).and_return("fake-job-id")

        authenticated_get export_path, user: user, organization: organization,
                                       params: { tool_name: "claude_code" }

        expect(response).to have_http_status(:accepted)
      end
    end
  end
end
