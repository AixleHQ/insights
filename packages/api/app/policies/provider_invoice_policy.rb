# frozen_string_literal: true

# Authorization for ingested provider invoices and their encrypted source
# documents (AIX-821). Viewing an invoice (including decrypting the original
# email and downloading its attachments for data-source traceability) is a
# member-level read, mirroring OrganizationConnectorPolicy#show?.
class ProviderInvoicePolicy < ApplicationPolicy
  def index?
    org_member?(record.organization) || global_admin?
  end

  def show?
    org_member?(record.organization) || global_admin?
  end

  # Decrypting the original raw MIME is the same read privilege as viewing the invoice.
  def original?
    show?
  end

  # Downloading an attachment (e.g. the PDF invoice) is likewise a member read.
  def attachment?
    show?
  end

  # The monthly billed/held summary is a member-level read like the list.
  def summary?
    index?
  end

  # Manually vouching for a held invoice flips whether its cost is billed, so it's
  # an owner-level action (mirrors other billing-affecting connector mutations).
  def verify?
    org_owner?(record.organization) || global_admin?
  end
end
