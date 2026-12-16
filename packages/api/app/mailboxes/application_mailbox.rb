# frozen_string_literal: true

class ApplicationMailbox < ActionMailbox::Base
  # Provider invoices arrive at invoices+<token>@<inbound-domain>. Route any
  # recipient whose local part starts with "invoices+" to the InvoicesMailbox,
  # which resolves the token to an organization connector.
  routing(/^invoices\+/i => :invoices)
end
