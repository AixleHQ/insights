# frozen_string_literal: true

require 'rails_helper'
require Rails.root.join('db/migrate/20261118130248_backfill_kiro_tool_account_token_hash')

RSpec.describe BackfillKiroToolAccountTokenHash do
  let(:membership) { create(:organization_membership) }

  it 'gives pre-existing kiro accounts a token_hash so they stay saveable, without a usable token' do
    account = create(:user_tool_account, tool_name: 'kiro', organization_membership: membership)
    account.update_columns(token_hash: nil, connection_state: 'active')

    described_class.new.up

    account.reload
    expect(account.token_hash).to be_present
    expect(account.update(external_username: 'renamed')).to be true
    expect(account).to be_active
  end

  it 'leaves accounts that already have a token alone' do
    account = create(:user_tool_account, tool_name: 'kiro', organization_membership: membership)

    expect { described_class.new.up }.not_to(change { account.reload.token_hash })
  end
end
