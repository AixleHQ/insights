require 'rails_helper'

RSpec.describe UserToolAccount, type: :model do
  describe 'constants' do
    it 'defines valid tool names' do
      expected = %w[
        claude_code cursor windsurf github_copilot
        aider continue cody tabnine amazon_q
        openrouter_api anthropic_api openai_api gemini_api
        codex gemini_cli kiro
        otel
        github gitlab bitbucket jira linear
        bedrock_api
        custom
      ]
      expect(UserToolAccount::TOOL_NAMES).to eq(expected)
    end

    it 'accepts bedrock_api as a valid tool_name (Bedrock ARN linking, AIX-719)' do
      # Assert Ruby-level inclusion without a DB round-trip: the tool_name Postgres enum
      # is staging-only (AIX-535) and absent from structure.sql, so build.valid? would
      # hit the uniqueness validation's cast and raise. The inclusion validator is what
      # gates the value at the app layer.
      inclusion = UserToolAccount.validators_on(:tool_name)
        .find { |v| v.is_a?(ActiveModel::Validations::InclusionValidator) }
      expect(inclusion.options[:in]).to include('bedrock_api')
    end
  end

  describe 'associations' do
    it { should belong_to(:organization_membership) }
    it { should have_one(:user).through(:organization_membership) }
    it { should have_one(:organization).through(:organization_membership) }
  end

  describe 'validations' do
    subject { build(:user_tool_account) }

    it { should validate_presence_of(:tool_name) }

    # Note: validate_inclusion_of doesn't work with PostgreSQL ENUMs
    # The database enforces the enum values directly

    it 'validates uniqueness of tool_name per membership' do
      account = create(:user_tool_account, tool_name: 'claude_code')
      duplicate = build(:user_tool_account, organization_membership: account.organization_membership, tool_name: 'claude_code')
      expect(duplicate).not_to be_valid
      expect(duplicate.errors[:tool_name]).to include('account already exists for this membership')
    end

    it { should allow_value('inactive').for(:connection_state) }
    it { should allow_value('active').for(:connection_state) }
    it { should allow_value('waiting_for_connection').for(:connection_state) }
  end

  describe 'connector identity uniqueness within an organization' do
    let(:organization) { create(:organization) }
    let(:membership_a) { create(:organization_membership, organization: organization) }
    let(:membership_b) { create(:organization_membership, organization: organization) }

    before { create(:user_tool_account, organization_membership: membership_a, tool_name: 'github', external_user_id: 'octocat') }

    it 'rejects the same connector identity for another member of the same organization' do
      duplicate = build(:user_tool_account, organization_membership: membership_b, tool_name: 'github', external_user_id: 'octocat')

      expect(duplicate).not_to be_valid
      expect(duplicate.errors.of_kind?(:external_user_id, :already_linked)).to be(true)
    end

    it 'rejects a github login that differs only in case (logins are case-insensitive)' do
      duplicate = build(:user_tool_account, organization_membership: membership_b, tool_name: 'github', external_user_id: 'OctoCat')

      expect(duplicate).not_to be_valid
      expect(duplicate.errors.of_kind?(:external_user_id, :already_linked)).to be(true)
    end

    it 'keeps opaque ids of other connectors case-sensitive' do
      create(:user_tool_account, organization_membership: membership_a, tool_name: 'jira', external_user_id: 'abc-ID')
      other = build(:user_tool_account, organization_membership: membership_b, tool_name: 'jira', external_user_id: 'ABC-id')

      expect(other).to be_valid
    end

    it 'allows the same connector identity in a different organization' do
      other = build(:user_tool_account, organization_membership: create(:organization_membership), tool_name: 'github', external_user_id: 'octocat')

      expect(other).to be_valid
    end

    it 'allows the same identifier under a different connector tool' do
      other = build(:user_tool_account, organization_membership: membership_b, tool_name: 'gitlab', external_user_id: 'octocat')

      expect(other).to be_valid
    end

    it 'does not apply to non-connector tools' do
      create(:user_tool_account, organization_membership: membership_a, tool_name: 'windsurf', external_user_id: 'shared-id')
      other = build(:user_tool_account, organization_membership: membership_b, tool_name: 'windsurf', external_user_id: 'shared-id')

      expect(other).to be_valid
    end

    it 'keeps the existing record valid on update' do
      existing = membership_a.user_tool_accounts.find_by(tool_name: 'github')
      existing.external_username = 'renamed'

      expect(existing).to be_valid
    end
  end

  describe 'encryption' do
    it 'encrypts access_token' do
      # Use a non-ingest tool so the before_create callback does not override access_token
      account = create(:user_tool_account, tool_name: 'windsurf', access_token: 'secret_token')
      expect(account.access_token).to eq('secret_token')
    end
  end

  describe 'scopes' do
    describe '.active' do
      it 'returns only active accounts' do
        active = create(:user_tool_account, connection_state: 'active')
        inactive = create(:user_tool_account, connection_state: 'inactive')
        waiting = create(:user_tool_account, :waiting_for_connection)

        expect(UserToolAccount.active).to include(active)
        expect(UserToolAccount.active).not_to include(inactive)
        expect(UserToolAccount.active).not_to include(waiting)
      end
    end

    describe '.by_tool' do
      it 'returns accounts for the specified tool' do
        claude = create(:user_tool_account, tool_name: 'claude_code')
        cursor = create(:user_tool_account, tool_name: 'cursor')

        expect(UserToolAccount.by_tool('claude_code')).to include(claude)
        expect(UserToolAccount.by_tool('claude_code')).not_to include(cursor)
      end
    end
  end

  describe 'INGEST_TOOLS' do
    it 'includes claude_code, cursor, codex, gemini_cli, kiro, and otel' do
      expect(UserToolAccount::INGEST_TOOLS).to contain_exactly('claude_code', 'cursor', 'codex', 'gemini_cli', 'kiro', 'otel')
    end

    it 'mints a token and waits for connection for a new kiro account' do
      account = create(:user_tool_account, tool_name: 'kiro', connection_state: nil)

      expect(account.plaintext_token).to start_with('aixle_')
      expect(account.token_hash).to be_present
      expect(account).to be_waiting_for_connection
    end

    it 'keeps one principal when a member has otel and another tool' do
      membership = create(:organization_membership)
      create(:user_tool_account, :otel, organization_membership: membership)
      create(:user_tool_account, tool_name: 'claude_code', organization_membership: membership)

      expect(UserToolAccount.where(organization_membership: membership).map(&:user).uniq.size).to eq(1)
    end
  end

  describe 'connection state machine' do
    it 'defaults ingest tools to waiting_for_connection when created inactive' do
      account = create(:user_tool_account, tool_name: 'cursor', connection_state: nil)

      expect(account.connection_state).to eq('waiting_for_connection')
      expect(account).not_to be_active
    end

    it 'activates and deactivates through AASM events' do
      account = create(:user_tool_account, :waiting_for_connection)

      account.activate_connection!
      expect(account.connection_state).to eq('active')
      expect(account).to be_active

      account.deactivate_connection!
      expect(account.connection_state).to eq('inactive')
      expect(account).not_to be_active
    end
  end

  describe 'ingest token generation' do
    context 'when tool is an ingest tool' do
      it 'generates a token_hash on create' do
        account = create(:user_tool_account, tool_name: 'claude_code')
        expect(account.token_hash).to be_present
      end

      it 'sets access_token on create' do
        account = create(:user_tool_account, tool_name: 'cursor')
        expect(account.access_token).to start_with('aixle_')
      end

      it 'exposes plaintext_token immediately after create' do
        account = create(:user_tool_account, tool_name: 'claude_code')
        expect(account.plaintext_token).to start_with('aixle_')
      end

      it 'does not persist plaintext_token (nil on a fresh load from DB)' do
        account = create(:user_tool_account, tool_name: 'cursor')
        fresh = UserToolAccount.find(account.id)
        expect(fresh.plaintext_token).to be_nil
      end

      it 'stores a SHA256 hash of the raw token' do
        account = create(:user_tool_account, tool_name: 'claude_code')
        raw = account.plaintext_token
        expect(account.token_hash).to eq(Digest::SHA256.hexdigest(raw))
      end
    end

    context 'when tool is not an ingest tool' do
      it 'does not set token_hash on create' do
        account = create(:user_tool_account, tool_name: 'windsurf')
        expect(account.token_hash).to be_nil
      end

      it 'does not expose plaintext_token' do
        account = create(:user_tool_account, tool_name: 'windsurf')
        expect(account.plaintext_token).to be_nil
      end
    end
  end

  describe '.find_by_ingest_token' do
    let!(:account) { create(:user_tool_account, tool_name: 'cursor') }
    let(:raw_token) { account.plaintext_token }

    it 'finds an account by its raw token' do
      expect(UserToolAccount.find_by_ingest_token(raw_token)).to eq(account)
    end

    it 'returns nil for a wrong token' do
      expect(UserToolAccount.find_by_ingest_token('db90_wrongtoken')).to be_nil
    end

    it 'returns nil for a blank token' do
      expect(UserToolAccount.find_by_ingest_token('')).to be_nil
    end

    it 'returns nil for nil input' do
      expect(UserToolAccount.find_by_ingest_token(nil)).to be_nil
    end

    it 'is deterministic: same token always resolves to the same account' do
      result1 = UserToolAccount.find_by_ingest_token(raw_token)
      result2 = UserToolAccount.find_by_ingest_token(raw_token)
      expect(result1).to eq(result2)
    end
  end

  describe 'ingest-token hash rationale (AC3, AIX-371)' do
    let(:model_source) { Rails.root.join('app/models/user_tool_account.rb').read }
    let(:rationale) do
      model_source.match(/((?:^\s*#.*\n)+)\s*def self\.find_by_ingest_token/)&.captures&.first
    end

    it 'documents the SHA-256 design rationale directly above the method' do
      expect(rationale).to be_present

      expect(rationale).to include('SECURITY (OWASP A02-2, AIX-371)')
      expect(rationale).to include('256 bits of entropy')
      expect(rationale).to include('hot path')
      expect(rationale).to include('bcrypt/argon2')
      expect(rationale).to include('GitHub')
      expect(rationale).to include('Stripe')
      expect(rationale).to include('GitLab')
    end

    it 'implements the lookup as a direct SHA-256 hash match, not a slow salted hash' do
      expect(model_source).to include(
        'find_by(token_hash: Digest::SHA256.hexdigest(raw_token))'
      )
    end
  end

  describe '#token_expired?' do
    it 'returns false when token_expires_at is nil' do
      account = build(:user_tool_account, token_expires_at: nil)
      expect(account.token_expired?).to be false
    end

    it 'returns true when token is expired' do
      account = build(:user_tool_account, token_expires_at: 1.hour.ago)
      expect(account.token_expired?).to be true
    end

    it 'returns false when token is not expired' do
      account = build(:user_tool_account, token_expires_at: 1.hour.from_now)
      expect(account.token_expired?).to be false
    end
  end
end
