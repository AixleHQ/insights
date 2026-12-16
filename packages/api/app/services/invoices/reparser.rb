# frozen_string_literal: true

module Invoices
  # Re-runs the deterministic parser over an already-ingested invoice's stored raw
  # MIME, refreshing parsed_lines / totals / invoiced_at / tier with the current
  # parser version. Used to backfill rows ingested before a parser improvement
  # (e.g. seat tiers or invoiced_at) without re-forwarding the emails.
  #
  # Skips rows whose raw MIME has aged out of retention (nothing to re-parse) and
  # self-test rows (never parsed). Returns a small result struct for reporting.
  class Reparser
    Result = Data.define(:reparsed, :skipped, :failed)

    def self.call(...) = new(...).call

    def initialize(scope: ProviderInvoice.inbound)
      @scope = scope
    end

    def call
      reparsed = 0
      skipped = 0
      failed = 0

      @scope.find_each do |invoice|
        mime = invoice.raw_mime
        if mime.blank?
          skipped += 1
          next
        end

        reparse_one(invoice, mime)
        reparsed += 1
      rescue StandardError => e
        failed += 1
        Rails.logger.warn("[Invoices::Reparser] Failed for #{invoice.id}: #{e.message}")
      end

      Result.new(reparsed: reparsed, skipped: skipped, failed: failed)
    end

    private

    def reparse_one(invoice, mime)
      mail = Mail.read_from_string(mime)
      parsed = Invoices::AnthropicParser.call(mail)
      lines_sum = parsed.lines.sum { |l| l[:amount].to_f }
      gate_ok = parsed.total.present? &&
                (lines_sum - parsed.total).abs <= ProviderInvoice::INTEGRITY_TOLERANCE

      invoice.update!(
        invoice_number: parsed.invoice_number,
        vendor_account_id: parsed.vendor_account_id,
        currency: parsed.currency,
        tax: parsed.tax,
        total: parsed.total,
        amount_paid: parsed.amount_paid,
        parsed_lines: parsed.lines,
        invoiced_at: parsed.invoiced_at,
        parse_status: gate_ok ? "parsed" : "needs_review"
      )
    end
  end
end
