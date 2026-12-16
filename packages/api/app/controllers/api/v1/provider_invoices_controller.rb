# frozen_string_literal: true

module Api
  module V1
    # Data-source traceability for ingested provider invoices (AIX-821): lets an
    # authorized member trace a billed cost back to the original forwarded email and
    # its attachments. The raw MIME is encrypted at rest in InvoiceRawStore, so the
    # original is decrypted on the fly behind authorization — never exposed via a
    # presigned URL over ciphertext.
    class ProviderInvoicesController < BaseController
      before_action :require_organization!
      before_action :set_invoice, only: %i[show original attachment verify]

      # GET /api/v1/organizations/:organization_id/invoices
      def index
        invoices = current_organization.provider_invoices.inbound
          .with_attached_attachments
          .order(received_at: :desc)
        authorize! invoices.new, to: :index?

        invoices = invoices.where(trust: params[:trust]) if params[:trust].present?
        render_collection(invoices, ProviderInvoiceSerializer)
      end

      # GET /api/v1/organizations/:organization_id/invoices/summary
      # Current-calendar-month totals, split by whether the cost is billed. Billed =
      # trusted-for-billing + parsed (what InvoiceAdapter projects); held = the rest
      # (forwarded/unverified awaiting review). Never summed into one figure so the
      # UI stays honest about what is trusted (FR-19 style, AIX-719).
      def summary
        authorize! current_organization.provider_invoices.new, to: :summary?

        month = parse_month(params[:month])
        range = month.beginning_of_day..month.end_of_month.end_of_day
        # Roll up by the receipt's own billing date (invoiced_at); fall back to arrival
        # time for legacy rows that predate date parsing. A receipt forwarded today may
        # belong to last month, so grouping on arrival would misfile it.
        scoped = current_organization.provider_invoices.inbound.parsed
          .where("COALESCE(invoiced_at, received_at) BETWEEN ? AND ?", range.begin, range.end)

        billed_scope = scoped.trusted_for_billing
        billed = billed_scope.sum(:total).to_f
        seat_total, extra_total = billed_split(billed_scope)
        held = scoped.needs_trust_review.where(manually_verified_at: nil).sum(:total).to_f

        render json: {
          data: {
            month: month.iso8601,
            billed_total: billed,
            billed_seat_total: seat_total,
            billed_extra_total: extra_total,
            held_total: held,
            invoice_count: scoped.count,
            currency: "usd"
          }.transform_keys { |k| k.to_s.camelize(:lower) }
        }
      end

      # PATCH /api/v1/organizations/:organization_id/invoices/:id/verify
      # Human vouch for a held (forwarded/unverified) invoice so its cost is billed.
      # Owner-level; layers on top of origin trust without rewriting it.
      def verify
        authorize! @invoice, to: :verify?

        previous_trust = @invoice.trust
        @invoice.verify!(current_user)

        OrganizationAuditLog.log(
          organization: current_organization,
          actor: current_user,
          action: "invoice.verify",
          resource: @invoice,
          tracked_changes: { previous_trust: previous_trust, invoice_id: @invoice.id },
          request: request
        )

        render_resource(@invoice, ProviderInvoiceSerializer)
      end

      # GET /api/v1/organizations/:organization_id/invoices/seat_timeline
      # Reconstructs the org's seat count over time from parsed invoices (AC:
      # seat timeline reconstructs and self-checks). Member-level read.
      def seat_timeline
        authorize! current_organization.provider_invoices.new, to: :index?

        result = Invoices::SeatTimeline.call(organization: current_organization)
        payload = {
          final_seats: result.final_seats,
          final_seats_by_tier: result.final_seats_by_tier,
          consistent: result.consistent,
          entries: result.entries.map do |entry|
            {
              invoice_id: entry.invoice_id,
              received_at: entry.received_at,
              kind: entry.kind,
              seats_before: entry.seats_before,
              delta: entry.delta,
              seats_after: entry.seats_after,
              seats_after_by_tier: entry.seats_after_by_tier,
              consistent: entry.consistent
            }.transform_keys { |k| k.to_s.camelize(:lower) }
          end
        }.transform_keys { |k| k.to_s.camelize(:lower) }

        render json: { data: payload }
      end

      # GET /api/v1/organizations/:organization_id/invoices/:id
      def show
        authorize! @invoice, to: :show?
        render_resource(@invoice, ProviderInvoiceSerializer)
      end

      # GET /api/v1/organizations/:organization_id/invoices/:id/original
      # Streams the decrypted original raw MIME (message/rfc822).
      def original
        authorize! @invoice, to: :original?

        mime = @invoice.raw_mime
        return render_not_found("Original email is no longer available") if mime.nil?

        send_data mime,
                  type: "message/rfc822",
                  filename: "#{@invoice.message_id.parameterize}.eml",
                  disposition: "attachment"
      end

      # GET /api/v1/organizations/:organization_id/invoices/:id/attachments/:index
      # Streams a single attachment (e.g. the PDF invoice) by its position.
      def attachment
        authorize! @invoice, to: :attachment?

        att = @invoice.attachments[params[:index].to_i]
        return render_not_found("Attachment not found") if att.nil?

        send_data att.download,
                  type: att.content_type,
                  filename: att.filename.to_s,
                  disposition: "attachment"
      end

      private

      # Splits a billed invoice scope into seat vs extra-usage cost by summing parsed
      # line amounts by kind. Seats = subscription + seat_proration; extra usage =
      # extra_usage (includes Auto-recharge overage). Tax/discount/other stay out of the
      # split for now — the two drivers we surface are seats and metered overage.
      SEAT_LINE_KINDS = %w[subscription seat_proration].freeze
      EXTRA_LINE_KINDS = %w[extra_usage].freeze

      def billed_split(scope)
        seat = 0.0
        extra = 0.0
        scope.pluck(:parsed_lines).each do |lines|
          Array(lines).each do |line|
            amount = line["amount"].to_f
            seat += amount if SEAT_LINE_KINDS.include?(line["kind"])
            extra += amount if EXTRA_LINE_KINDS.include?(line["kind"])
          end
        end
        [ seat, extra ]
      end

      def set_invoice
        @invoice = current_organization.provider_invoices.find(params[:id])
      end

      # Parses the ?month=YYYY-MM-DD filter to the first of that month. A malformed
      # value must not 500 — fall back to the current month.
      def parse_month(raw)
        return Date.current.beginning_of_month if raw.blank?

        Date.parse(raw).beginning_of_month
      rescue ArgumentError, Date::Error
        Date.current.beginning_of_month
      end

      def render_not_found(message)
        render json: { error: "Not Found", message: message }, status: :not_found
      end
    end
  end
end
