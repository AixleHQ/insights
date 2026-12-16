# frozen_string_literal: true

namespace :invoices do
  desc "Re-parse ingested invoices from stored raw MIME to backfill tier / invoiced_at (AIX-755). ORG_ID optional to scope to one org."
  task reparse: :environment do
    scope = ProviderInvoice.inbound
    if (org_id = ENV["ORG_ID"]).present?
      scope = scope.where(organization_id: org_id)
      puts "[invoices:reparse] Scoped to organization #{org_id}"
    end

    puts "[invoices:reparse] Reparsing #{scope.count} inbound invoices…"
    result = Invoices::Reparser.call(scope: scope)
    puts "[invoices:reparse] Done. reparsed=#{result.reparsed} skipped(no raw)=#{result.skipped} failed=#{result.failed}"
  end
end
