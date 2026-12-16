# frozen_string_literal: true

require 'rails_helper'

RSpec.describe ToolEventPolicy do
  let(:user) { create(:user) }
  let(:admin_user) { create(:user, :global_admin) }
  let(:organization) { create(:organization) }
  let(:tool_event) { create(:tool_event, organization: organization, user: user) }

  def policy(record, user:, organization: nil)
    described_class.new(record, user: user, organization: organization)
  end

  describe 'organization member' do
    before { create(:organization_membership, user: user, organization: organization, role: 'member') }

    it 'allows index access' do
      expect(policy(tool_event, user: user, organization: organization)).to be_index
    end

    it 'allows show access to own events' do
      expect(policy(tool_event, user: user, organization: organization)).to be_show
    end

    it 'denies show access to another member\'s event (AIX-867)' do
      other = create(:user)
      create(:organization_membership, user: other, organization: organization, role: 'member')
      peer_event = create(:tool_event, organization: organization, user: other)

      expect(policy(peer_event, user: user, organization: organization)).not_to be_show
    end

    it 'allows create access' do
      expect(policy(tool_event, user: user, organization: organization)).to be_create
    end

    it 'denies update access' do
      expect(policy(tool_event, user: user, organization: organization)).not_to be_update
    end

    it 'denies destroy access' do
      expect(policy(tool_event, user: user, organization: organization)).not_to be_destroy
    end
  end

  describe 'organization admin' do
    before { create(:organization_membership, user: user, organization: organization, role: 'owner') }

    it 'allows index access' do
      expect(policy(tool_event, user: user, organization: organization)).to be_index
    end

    it 'allows show access' do
      expect(policy(tool_event, user: user, organization: organization)).to be_show
    end

    it 'allows create access' do
      expect(policy(tool_event, user: user, organization: organization)).to be_create
    end

    it 'allows update access' do
      expect(policy(tool_event, user: user, organization: organization)).to be_update
    end

    it 'allows destroy access' do
      expect(policy(tool_event, user: user, organization: organization)).to be_destroy
    end
  end

  describe 'global admin' do
    it 'allows index access to any event' do
      expect(policy(tool_event, user: admin_user)).to be_index
    end

    it 'allows show access to any event' do
      expect(policy(tool_event, user: admin_user)).to be_show
    end

    it 'allows create access to any event' do
      expect(policy(tool_event, user: admin_user)).to be_create
    end

    it 'allows update access to any event' do
      expect(policy(tool_event, user: admin_user)).to be_update
    end

    it 'allows destroy access to any event' do
      expect(policy(tool_event, user: admin_user)).to be_destroy
    end
  end

  describe 'organization viewer' do
    before { create(:organization_membership, :viewer, user: user, organization: organization) }

    it 'allows index but denies show without a viewed project and denies create' do
      expect(policy(tool_event, user: user, organization: organization)).to be_index
      expect(policy(tool_event, user: user, organization: organization)).not_to be_show
      expect(policy(tool_event, user: user, organization: organization)).not_to be_create
    end

    it 'still lets a global admin create' do
      create(:organization_membership, :viewer, user: admin_user, organization: organization)
      expect(policy(tool_event, user: admin_user, organization: organization)).to be_create
    end
  end

  describe 'project-level role on create?' do
    let(:project) { create(:project, organization: organization) }
    let(:project_event) { create(:tool_event, organization: organization, user: user, project: project) }

    before { create(:organization_membership, user: user, organization: organization, role: 'member') }

    it 'denies an org member who is a viewer on the event project' do
      create(:project_membership, :viewer, user: user, project: project)
      expect(policy(project_event, user: user, organization: organization)).not_to be_create
    end

    it 'allows an org member who is a project member' do
      create(:project_membership, user: user, project: project)
      expect(policy(project_event, user: user, organization: organization)).to be_create
    end

    it 'allows an org member with no project membership row (org-level result)' do
      expect(policy(project_event, user: user, organization: organization)).to be_create
    end

    it 'allows an org owner even without project membership' do
      owner = create(:user)
      create(:organization_membership, user: owner, organization: organization, role: 'owner')
      expect(policy(project_event, user: owner, organization: organization)).to be_create
    end

    it 'allows a global admin who is a project viewer' do
      create(:organization_membership, user: admin_user, organization: organization, role: 'member')
      create(:project_membership, :viewer, user: admin_user, project: project)
      expect(policy(project_event, user: admin_user, organization: organization)).to be_create
    end
  end

  describe 'non-member' do
    let(:non_member) { create(:user) }

    it 'denies index access' do
      expect(policy(tool_event, user: non_member, organization: organization)).not_to be_index
    end

    it 'denies show access' do
      expect(policy(tool_event, user: non_member, organization: organization)).not_to be_show
    end

    it 'denies create access' do
      expect(policy(tool_event, user: non_member, organization: organization)).not_to be_create
    end

    it 'denies update access' do
      expect(policy(tool_event, user: non_member, organization: organization)).not_to be_update
    end

    it 'denies destroy access' do
      expect(policy(tool_event, user: non_member, organization: organization)).not_to be_destroy
    end
  end

  describe 'relation_scope' do
    let(:other_org) { create(:organization) }
    let(:other_event) { create(:tool_event, organization: other_org) }
    let(:other_member) { create(:user) }
    let(:other_member_event) { create(:tool_event, organization: organization, user: other_member) }
    let(:unattributed_event) { create(:tool_event, organization: organization, user: nil) }

    def scope_for(actor)
      policy(tool_event, user: actor, organization: organization)
        .apply_scope(ToolEvent.all, type: :active_record_relation)
    end

    context 'PM (org member without owned projects)' do
      before do
        create(:organization_membership, user: user, organization: organization, role: 'member')
        create(:organization_membership, user: other_member, organization: organization, role: 'member')
      end

      it 'includes only own events' do
        tool_event
        other_member_event
        unattributed_event
        expect(scope_for(user)).to contain_exactly(tool_event)
      end

      it 'excludes events from other organizations' do
        other_event
        expect(scope_for(user)).not_to include(other_event)
      end
    end

    context 'PO (org member owning a project)' do
      let(:owned_project) { create(:project, organization: organization) }
      let(:foreign_project) { create(:project, organization: organization) }
      let(:owned_event) { create(:tool_event, organization: organization, user: other_member, project: owned_project) }
      let(:foreign_event) { create(:tool_event, organization: organization, user: other_member, project: foreign_project) }
      let(:own_foreign_event) { create(:tool_event, organization: organization, user: user, project: foreign_project) }

      before do
        create(:organization_membership, user: user, organization: organization, role: 'member')
        create(:organization_membership, user: other_member, organization: organization, role: 'member')
        create(:project_membership, :owner, user: user, project: owned_project)
      end

      it 'sees owned-project events plus own events, nothing else (union)' do
        owned_event
        foreign_event
        own_foreign_event
        unattributed_event
        tool_event # the actor's own event without a project is part of 'plus own'
        expect(scope_for(user)).to contain_exactly(owned_event, own_foreign_event, tool_event)
      end

      it 'narrows immediately when the project ownership is removed' do
        owned_event
        expect(scope_for(user)).to include(owned_event)
        # delete_all: bypasses the last-owner guard (ensure_not_last_owner) on purpose
        ProjectMembership.where(user: user, project: owned_project).delete_all
        expect(scope_for(user)).not_to include(owned_event)
      end

      it 'allows show for owned-project events and denies foreign ones' do
        expect(policy(owned_event, user: user, organization: organization)).to be_show
        expect(policy(foreign_event, user: user, organization: organization)).not_to be_show
        expect(policy(own_foreign_event, user: user, organization: organization)).to be_show
      end
    end

    context 'PM show? on a colleague event' do
      before do
        create(:organization_membership, user: user, organization: organization, role: 'member')
        create(:organization_membership, user: other_member, organization: organization, role: 'member')
      end

      it 'is denied' do
        expect(policy(other_member_event, user: user, organization: organization)).not_to be_show
      end
    end

    # PRD US 10 [AMENDED 2026-11-09]: V reads the projects they view, nothing org-wide.
    context 'viewer (V)' do
      let(:project_a) { create(:project, organization: organization) }
      let(:project_b) { create(:project, organization: organization) }
      let(:event_a) { create(:tool_event, organization: organization, user: other_member, project: project_a) }
      let(:event_b) { create(:tool_event, organization: organization, user: other_member, project: project_b) }
      let(:event_no_project) { create(:tool_event, organization: organization, user: other_member, project: nil) }

      before { create(:organization_membership, user: other_member, organization: organization, role: 'member') }

      context 'project viewer of A (org role member)' do
        before do
          create(:organization_membership, user: user, organization: organization, role: 'member')
          create(:project_membership, :viewer, user: user, project: project_a)
        end

        it 'sees A events and own events only, not B or colleagues without a project' do
          event_a
          event_b
          event_no_project
          # scope_for builds tool_event (the actor's own project-less event) lazily
          expect(scope_for(user)).to contain_exactly(event_a, tool_event)
        end

        it 'allows show for A events and denies B and project-less events' do
          expect(policy(event_a, user: user, organization: organization)).to be_show
          expect(policy(event_b, user: user, organization: organization)).not_to be_show
          expect(policy(event_no_project, user: user, organization: organization)).not_to be_show
        end

        it 'is not widened by a viewer row in another organization' do
          other_project = create(:project, organization: other_org)
          create(:organization_membership, user: user, organization: other_org, role: 'member')
          create(:project_membership, :viewer, user: user, project: other_project)
          foreign = create(:tool_event, organization: other_org, user: other_member, project: other_project)
          expect(scope_for(user)).not_to include(foreign)
        end
      end

      context 'org-role viewer with a project-viewer membership of A' do
        before do
          create(:organization_membership, user: user, organization: organization, role: 'viewer')
          create(:project_membership, :viewer, user: user, project: project_a)
        end

        it 'sees A events only' do
          event_a
          event_b
          event_no_project
          expect(scope_for(user)).to contain_exactly(event_a)
          expect(policy(event_a, user: user, organization: organization)).to be_show
          expect(policy(event_b, user: user, organization: organization)).not_to be_show
        end
      end

      context 'org-role viewer without any project-viewer membership' do
        before { create(:organization_membership, user: user, organization: organization, role: 'viewer') }

        it 'sees nothing' do
          other_member_event
          event_a
          unattributed_event
          expect(scope_for(user)).to be_empty
          expect(policy(other_member_event, user: user, organization: organization)).not_to be_show
        end
      end

      context 'V of A and PM of B' do
        before do
          create(:organization_membership, user: user, organization: organization, role: 'member')
          create(:project_membership, :viewer, user: user, project: project_a)
          create(:project_membership, user: user, project: project_b)
        end

        it 'sees A events and own events only (B colleagues stay hidden)' do
          event_a
          event_b
          # tool_event is the actor's own event (built lazily by scope_for); B colleagues stay hidden
          expect(scope_for(user)).to contain_exactly(event_a, tool_event)
        end
      end

      context 'PO of A and V of B' do
        let(:project_c) { create(:project, organization: organization) }
        let(:event_c) { create(:tool_event, organization: organization, user: other_member, project: project_c) }

        before do
          create(:organization_membership, user: user, organization: organization, role: 'member')
          create(:project_membership, :owner, user: user, project: project_a)
          create(:project_membership, :viewer, user: user, project: project_b)
        end

        it 'sees A and B events plus own, not project C or colleagues without a project' do
          event_a
          event_b
          event_c
          event_no_project
          expect(scope_for(user)).to contain_exactly(event_a, event_b, tool_event)
        end

        it 'allows show for A and B and denies C' do
          expect(policy(event_a, user: user, organization: organization)).to be_show
          expect(policy(event_b, user: user, organization: organization)).to be_show
          expect(policy(event_c, user: user, organization: organization)).not_to be_show
        end
      end

      context 'stale viewer row after leaving the organization' do
        before do
          create(:organization_membership, user: user, organization: organization, role: 'member')
          create(:project_membership, :viewer, user: user, project: project_a)
          OrganizationMembership.where(user: user, organization: organization).delete_all
        end

        it 'grants nothing' do
          event_a
          expect(scope_for(user)).to be_empty
          expect(policy(event_a, user: user, organization: organization)).not_to be_show
        end
      end
    end

    context 'non-member' do
      it 'sees nothing' do
        other_member_event
        expect(scope_for(create(:user))).to be_empty
      end
    end

    context 'org owner' do
      before do
        create(:organization_membership, user: user, organization: organization, role: 'owner')
        create(:organization_membership, user: other_member, organization: organization, role: 'member')
      end

      it 'includes all org events including unattributed ones' do
        p = policy(tool_event, user: user, organization: organization)
        scope = p.apply_scope(ToolEvent.all, type: :active_record_relation)

        expect(scope).to include(tool_event)
        expect(scope).to include(other_member_event)
        expect(scope).to include(unattributed_event)
      end

      it 'excludes events from other organizations' do
        p = policy(tool_event, user: user, organization: organization)
        scope = p.apply_scope(ToolEvent.all, type: :active_record_relation)

        expect(scope).not_to include(other_event)
      end
    end

    it 'returns all events for global admin without a membership' do
      p = policy(tool_event, user: admin_user, organization: organization)
      scope = p.apply_scope(ToolEvent.all, type: :active_record_relation)

      expect(scope).to include(tool_event)
      expect(scope).to include(other_event)
    end
  end
end
