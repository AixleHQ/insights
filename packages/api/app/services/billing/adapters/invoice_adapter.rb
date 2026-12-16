# frozen_string_literal: true

module Billing
  module Adapters
    # Projects parsed email invoices (provider_invoices, Stage C) into billing_line_items
    # (AIX-821). An adapter mirroring CloudCostAdapter: returns attribute hashes for
    # Billing::LineItemProjector to upsert — it never writes rows itself. Registered in
    # LineItemProjector::ADAPTERS alongside the AIX-719 billing plane.
    #
    # Guard on the SINK (#source_available?): kept so the adapter degrades to a no-op if
    # the billing_line_items table is absent (e.g. a rollback mid-deploy), rather than
    # raising during projection.
    #
    # Line taxonomy → billing_model mapping (per AIX-719 / spike §Stage D):
    #   subscription, seat_proration → seat   (feeds seat cost; per-tier split in metadata)
    #   extra_usage                  → usage  (billed; includes "Auto-recharge credits")
    #   prepaid_credits              → NOT a cost row (a purchase; belongs in a credit
    #                                  ledger, deferred) — never projected as period cost
    #   tax, discount, other         → excluded from period cost (kept on the source row)
    class InvoiceAdapter
      BILLING_MODEL_BY_KIND = {
        "subscription" => "seat",
        "seat_proration" => "seat",
        "extra_usage" => "usage"
      }.freeze

      def initialize(organization:, start_date:, end_date:)
        @organization = organization
        @start_date = start_date.to_date
        @end_date = end_date.to_date
      end

      def call
        return [] unless source_available?

        invoices.flat_map { |invoice| build_line_items(invoice) }
      end

      private

      attr_reader :organization, :start_date, :end_date

      # Guard on the SINK, not the source: our source (provider_invoices) exists on this
      # branch; what is missing is billing_line_items. No plane → nothing to project into.
      def source_available?
        defined?(BillingLineItem) && BillingLineItem.table_exists?
      rescue StandardError
        false
      end

      # Only trusted-origin, cleanly-parsed inbound invoices become billed cost.
      # forwarded/unverified receipts still ingest and parse, but are held out of
      # billing until either the origin verifies or a human vouches for the source
      # (AIX-821: SPF-fail invoice is held out of billed cost until confirmed).
      def invoices
        organization.provider_invoices
                    .inbound
                    .trusted_for_billing
                    .parsed
                    .where(received_at: start_date.beginning_of_day..end_date.end_of_day)
      end

      # One cost row per projectable line, aggregated by billing_model so a proration pair
      # (remaining + unused) collapses to its net seat cost. Non-cost kinds (prepaid,
      # tax, discount, other) are dropped here — kept only on the source invoice row.
      def build_line_items(invoice)
        day = invoice.received_at.to_date

        projectable = Array(invoice.parsed_lines).filter_map do |line|
          model = BILLING_MODEL_BY_KIND[line["kind"]]
          next if model.nil?

          [ model, line["amount"].to_f ]
        end

        projectable
          .group_by(&:first)
          .map do |billing_model, pairs|
            tiers = billing_model == "seat" ? tier_breakdown(invoice) : nil
            line_item(invoice, billing_model, pairs.sum(&:last), day, tier_breakdown: tiers)
          end
      end

      # Net seat spend split by tier ("premium"/"standard") from the seat-bearing lines.
      # Kept as billing metadata only — the projected cost stays a single net seat row so
      # spend_query aggregation is untouched (AIX-821). nil when no tier is present.
      def tier_breakdown(invoice)
        breakdown = Array(invoice.parsed_lines).each_with_object(Hash.new(0.0)) do |line, acc|
          next unless BILLING_MODEL_BY_KIND[line["kind"]] == "seat"

          tier = line["tier"]
          next if tier.blank?

          acc[tier] += line["amount"].to_f
        end
        breakdown.presence
      end

      def line_item(invoice, billing_model, cost_usd, day, tier_breakdown: nil)
        metadata = {
          "source" => "email_invoice",
          "invoice_number" => invoice.invoice_number,
          # Provenance stamp: drills a projected figure back to the exact invoice and,
          # through its raw_key, to the original encrypted email (traceability chain).
          "source_ref" => { "type" => "provider_invoice", "provider_invoice_id" => invoice.id }
        }
        metadata["tier_breakdown"] = tier_breakdown if tier_breakdown.present?

        {
          organization_id: organization.id,
          organization_connector_id: invoice.organization_connector_id,
          user_id: nil,
          project_id: nil,
          provider: "anthropic",
          billing_model: billing_model,
          period_grain: "day",
          period_start: day,
          period_end: day,
          model: nil,
          subproduct: invoice.vendor_account_id,
          cost_usd: cost_usd.round(6),
          cost_source: "billed",
          native_unit: "usd",
          native_amount: cost_usd.round(6),
          metadata: metadata
        }
      end
    end
  end
end
