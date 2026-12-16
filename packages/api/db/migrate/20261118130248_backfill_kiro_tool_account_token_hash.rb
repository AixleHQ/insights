# frozen_string_literal: true

# Kiro joined UserToolAccount::INGEST_TOOLS (FLOW-222), which makes token_hash
# mandatory for it. Accounts created before that have none and would fail
# validation on any save. Give them the digest of a random value nobody holds:
# the plaintext is never stored or returned, so the account cannot authenticate
# until its owner regenerates the token.
class BackfillKiroToolAccountTokenHash < ActiveRecord::Migration[8.1]
  class MigrationToolAccount < ActiveRecord::Base
    self.table_name = "user_tool_accounts"
  end

  def up
    MigrationToolAccount.where(tool_name: "kiro", token_hash: nil).find_each do |account|
      account.update_columns(token_hash: Digest::SHA256.hexdigest(SecureRandom.hex(32)))
    end
  end

  def down
    # Not reversible by design: the placeholder digests carry no information and
    # removing them would only re-break saving those accounts.
  end
end
