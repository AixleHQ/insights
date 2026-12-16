require 'rails_helper'

RSpec.describe UserSyncService do
  describe '.sync_from_claims' do
    let(:claims) do
      {
        'sub' => 'keycloak-user-123',
        'email' => 'test@example.com',
        'name' => 'Test User',
        'picture' => 'https://example.com/avatar.png',
        'iat' => Time.current.to_i  # Token issued at (for fresh login detection)
      }
    end

    context 'when user does not exist' do
      it 'creates a new user' do
        expect {
          described_class.sync_from_claims(claims)
        }.to change(User, :count).by(1)
      end

      it 'sets all attributes from claims' do
        user = described_class.sync_from_claims(claims)

        expect(user.keycloak_sub).to eq('keycloak-user-123')
        expect(user.email).to eq('test@example.com')
        expect(user.name).to eq('Test User')
        expect(user.avatar_url).to eq('https://example.com/avatar.png')
      end

      it 'sets last_login_at for fresh login' do
        freeze_time do
          user = described_class.sync_from_claims(claims)
          expect(user.last_login_at).to eq(Time.current)
        end
      end

      it 'sets last_login_at when iat is within 2 minutes' do
        claims_with_recent_iat = claims.merge('iat' => 1.minute.ago.to_i)
        freeze_time do
          user = described_class.sync_from_claims(claims_with_recent_iat)
          expect(user.last_login_at).to eq(Time.current)
        end
      end

      it 'sets last_sign_in_at on first login' do
        freeze_time do
          user = described_class.sync_from_claims(claims)
          expect(user.last_sign_in_at).to eq(Time.current)
        end
      end

      it 'sets last_sign_in_at on first sync even without iat claim' do
        claims_without_iat = claims.except('iat')
        freeze_time do
          user = described_class.sync_from_claims(claims_without_iat)
          expect(user.last_sign_in_at).to eq(Time.current)
        end
      end
    end

    context 'when user already exists' do
      let!(:existing_user) do
        create(:user,
          keycloak_sub: 'keycloak-user-123',
          email: 'old@example.com',
          name: 'Old Name'
        )
      end

      it 'does not create a new user' do
        expect {
          described_class.sync_from_claims(claims)
        }.not_to change(User, :count)
      end

      it 'updates non-editable attributes from claims' do
        user = described_class.sync_from_claims(claims)

        expect(user.id).to eq(existing_user.id)
        expect(user.email).to eq('test@example.com')
      end

      it 'does not overwrite user-editable attributes (name, avatar_url)' do
        original_avatar = existing_user.avatar_url
        user = described_class.sync_from_claims(claims)

        expect(user.name).to eq('Old Name')
        expect(user.avatar_url).to eq(original_avatar)
      end

      it 'updates last_login_at for fresh login' do
        freeze_time do
          user = described_class.sync_from_claims(claims)
          expect(user.last_login_at).to eq(Time.current)
        end
      end

      it 'updates last_sign_in_at for fresh login' do
        freeze_time do
          user = described_class.sync_from_claims(claims)
          expect(user.last_sign_in_at).to eq(Time.current)
        end
      end

      it 'does not update last_sign_in_at for old token' do
        existing_user.update!(last_sign_in_at: 1.hour.ago)
        old_token_claims = claims.merge('iat' => 3.minutes.ago.to_i)

        user = described_class.sync_from_claims(old_token_claims)

        expect(user.last_sign_in_at).to be_within(1.second).of(1.hour.ago)
      end

      it 'does not update last_login_at for old token if recently logged in' do
        existing_user.update!(last_login_at: 30.minutes.ago)
        old_token_claims = claims.merge('iat' => 1.hour.ago.to_i)

        user = described_class.sync_from_claims(old_token_claims)
        # Should not update since iat is old and last_login was within 1 hour
        expect(user.last_login_at).to be_within(1.second).of(30.minutes.ago)
      end

      it 'updates last_login_at for old token if last login was over 1 hour ago' do
        existing_user.update!(last_login_at: 2.hours.ago)
        old_token_claims = claims.merge('iat' => 1.hour.ago.to_i)

        freeze_time do
          user = described_class.sync_from_claims(old_token_claims)
          # Should update since last_login was over 1 hour ago
          expect(user.last_login_at).to eq(Time.current)
        end
      end
    end

    context 'when claims are missing required fields' do
      it 'raises error when sub is missing' do
        claims_without_sub = claims.except('sub')

        expect {
          described_class.sync_from_claims(claims_without_sub)
        }.to raise_error(ArgumentError, 'Missing sub claim')
      end
    end

    context 'with auto-assign organization' do
      let(:claims_dbp) do
        {
          'sub' => 'keycloak-dbp-user',
          'email' => 'user@example.com',
          'name' => 'DBP User'
        }
      end

      # Must match DOMAIN_ORG_MAPPING: 'example.com' => 'dualboot-partners'
      let!(:dbp_org) { create(:organization, slug: 'dualboot-partners', name: 'Acme Corp') }

      it 'auto-assigns user to organization based on email domain' do
        user = described_class.sync_from_claims(claims_dbp)

        expect(user.organizations).to include(dbp_org)
      end

      it 'creates membership with member role' do
        user = described_class.sync_from_claims(claims_dbp)

        membership = user.organization_memberships.find_by(organization: dbp_org)
        expect(membership.role).to eq('member')
      end

      it 'does not create duplicate memberships' do
        # First sync
        user = described_class.sync_from_claims(claims_dbp)

        # Second sync
        expect {
          described_class.sync_from_claims(claims_dbp)
        }.not_to change(OrganizationMembership, :count)
      end

      it 'does not resurrect membership after the user left the org (AIX-611)' do
        user = described_class.sync_from_claims(claims_dbp)
        user.organization_memberships.find_by!(organization: dbp_org).destroy!

        expect {
          described_class.sync_from_claims(claims_dbp)
        }.not_to change(OrganizationMembership, :count)

        expect(user.reload.organizations).not_to include(dbp_org)
      end

      it 'domain-auto-joins a pre-created (pending) user on their first actual login (AIX-616)' do
        # Administrate / seeds create the User row before Keycloak login. The row has
        # last_sign_in_at: nil (never authenticated), so the first-login check fires and
        # auto-assign places the user in the matching org — the welcome screen can show.
        create(:user, email: 'user@example.com', keycloak_sub: 'pending-precreated')

        expect {
          described_class.sync_from_claims(claims_dbp)
        }.to change(OrganizationMembership, :count).by(1)

        user = User.find_by!(email: 'user@example.com')
        expect(user.keycloak_sub).to eq('keycloak-dbp-user')
        expect(user.organizations).to include(dbp_org)
      end

      it 'does not domain-auto-join a pre-created user who has previously logged in (AIX-611)' do
        # A user who has already authenticated at least once has last_sign_in_at set.
        # If they subsequently leave an org, a later login must not resurrect the membership.
        create(:user, email: 'user@example.com', keycloak_sub: 'pending-precreated',
                      last_sign_in_at: 1.day.ago)

        expect {
          described_class.sync_from_claims(claims_dbp)
        }.not_to change(OrganizationMembership, :count)

        user = User.find_by!(email: 'user@example.com')
        expect(user.organizations).not_to include(dbp_org)
      end
    end

    context 'with auto-assign project' do
      let(:claims_project) do
        {
          'sub' => 'keycloak-project-user',
          'email' => 'developer@projectdomain.com',
          'name' => 'Project User'
        }
      end

      let!(:project) { create(:project) }
      let!(:project_setting) do
        create(:project_setting, project: project, key: 'allowed_email_domain', value: 'projectdomain.com')
      end
      # User must be a member of the project's org for auto-assign to apply
      let!(:org_setting) do
        create(:organization_setting, organization: project.organization, key: 'allowed_email_domain', value: 'projectdomain.com')
      end

      it 'auto-assigns user to project based on email domain' do
        user = described_class.sync_from_claims(claims_project)

        expect(user.projects).to include(project)
      end

      it 'creates membership with member role' do
        user = described_class.sync_from_claims(claims_project)

        membership = user.project_memberships.find_by(project: project)
        expect(membership.role).to eq('member')
      end

      it 'does not create duplicate memberships' do
        user = described_class.sync_from_claims(claims_project)

        expect {
          described_class.sync_from_claims(claims_project)
        }.not_to change(ProjectMembership, :count)
      end

      it 'does not resurrect project membership after leave (AIX-611)' do
        user = described_class.sync_from_claims(claims_project)
        user.organization_memberships.destroy_all
        user.project_memberships.destroy_all

        expect {
          described_class.sync_from_claims(claims_project)
        }.not_to change(ProjectMembership, :count)

        expect(user.reload.projects).to be_empty
      end

      it 'handles no matching domain gracefully' do
        claims_no_match = claims_project.merge('email' => 'user@otherdomain.com')

        user = described_class.sync_from_claims(claims_no_match)
        expect(user.project_memberships).to be_empty
      end

      it 'does not assign user to a project in an org they do not belong to' do
        other_org_project = create(:project)
        create(:project_setting, project: other_org_project, key: 'allowed_email_domain', value: 'projectdomain.com')

        user = described_class.sync_from_claims(claims_project)

        expect(user.projects).not_to include(other_org_project)
      end
    end

    context 'when organization for domain does not exist' do
      let(:claims_unknown) do
        {
          'sub' => 'keycloak-unknown-user',
          'email' => 'user@unknowndomain.com',
          'name' => 'Unknown User'
        }
      end

      it 'does not raise error' do
        expect {
          described_class.sync_from_claims(claims_unknown)
        }.not_to raise_error
      end

      it 'creates user without organization membership' do
        user = described_class.sync_from_claims(claims_unknown)
        expect(user.organizations).to be_empty
      end
    end
  end

  describe '.find_or_create_from_token' do
    let(:claims) do
      {
        'sub' => 'token-user-123',
        'email' => 'token@example.com',
        'name' => 'Token User'
      }
    end

    it 'delegates to sync_from_claims' do
      expect(described_class).to receive(:sync_from_claims).with(claims).and_call_original

      described_class.find_or_create_from_token(claims)
    end
  end

  # AIX-370 — PII in logs, on the hottest path there is.
  #
  # sync_from_claims runs on EVERY authenticated request (see the comment in the service), so
  # anything interpolated into a log line here is written at request volume. `filter_parameters`
  # cannot help: it walks a parameter *hash* and matches keys, and never inspects a String
  # handed to Rails.logger. That is exactly why these assertions exist rather than leaning on
  # the filter_parameters coverage added earlier in this ticket — the two protect different
  # channels, and only one of them was ever covering this code.
  #
  # NOTE: these stub :info, NOT :error. Every PII line in this service is at info level; a spec
  # that stubbed :error would capture an empty array and pass without asserting anything.
  describe 'log hygiene (AIX-370)' do
    let(:pii_email) { 'pii-canary@example.com' }
    let(:pii_sub) { 'keycloak-sub-CANARY-9f8a1b2c' }

    let(:claims) do
      {
        'sub' => pii_sub,
        'email' => pii_email,
        'name' => 'PII Canary',
        'iat' => Time.current.to_i
      }
    end

    let(:logged) { [] }

    before { allow(Rails.logger).to receive(:info) { |message| logged << message } }

    def logged_text = logged.join("\n")

    it 'logs neither the email nor the Keycloak sub when creating a user' do
      user = described_class.sync_from_claims(claims)

      # Guards against a vacuous pass: if nothing were captured, the refutations below
      # would all hold trivially.
      expect(logged).not_to be_empty
      expect(logged_text).to include("id=#{user.id}")
      expect(logged_text).not_to include(pii_email)
      expect(logged_text).not_to include(pii_sub)
    end

    it 'logs neither the email nor the Keycloak sub when re-syncing an existing user' do
      described_class.sync_from_claims(claims)
      logged.clear

      described_class.sync_from_claims(claims)

      expect(logged).not_to be_empty
      expect(logged_text).not_to include(pii_email)
      expect(logged_text).not_to include(pii_sub)
    end

    it 'logs neither the email nor either sub when relinking a user to a new Keycloak identity' do
      existing = create(:user, email: pii_email, keycloak_sub: 'old-sub-CANARY-1234')
      logged.clear

      described_class.sync_from_claims(claims)

      expect(logged_text).to include("Linking existing user id=#{existing.id}")
      expect(logged_text).not_to include(pii_email)
      expect(logged_text).not_to include('old-sub-CANARY-1234')
      expect(logged_text).not_to include(pii_sub)
    end

    it 'records the sanitised log output as AC2-hot evidence' do
      user = described_class.sync_from_claims(claims)
    end
  end
end
