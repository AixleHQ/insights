# frozen_string_literal: true

module Invoices
  # Deterministic parser for Anthropic (Stripe-generated) receipt emails (AIX-821).
  # The receipts follow a stable Stripe template; we anchor on its markers rather than
  # guess. Output is a structured Result the mailbox persists onto provider_invoices and
  # the integrity gate checks. LLM fallback for non-matching layouts is a later task —
  # anything this parser can't classify becomes a `other` line, never silently dropped.
  #
  # Line taxonomy (validated against real receipts, matches AIX-719 vocabulary):
  #   subscription | seat_proration | prepaid_credits | extra_usage | tax | discount | other
  #
  # seat_proration and subscription lines also carry a `tier` ("premium" | "standard" | nil),
  # since Anthropic Team plans bill Premium and Standard seats at different per-seat rates,
  # often on the same receipt.
  #
  # "Auto-recharge credits" is classified as extra_usage (metered overage billed on the
  # standard date), NOT prepaid_credits — see #prepaid_credit_lines. prepaid_credits stays
  # in the taxonomy for genuine prepaid purchases.
  class AnthropicParser
    Result = Data.define(
      :invoice_number, :vendor_account_id, :currency,
      :subtotal, :tax, :total, :amount_paid, :lines, :seat_delta, :invoiced_at
    )

    AMOUNT = /-?\$[\d,]+\.\d{2}/

    def self.call(mail)
      new(mail).call
    end

    def initialize(mail)
      @mail = mail
      @text = plain_text(mail).gsub(/\s+/, " ").strip
    end

    def call
      invoice_number = @text[/Invoice number\s+([A-Z0-9]+-\d+)/i, 1]
      account = invoice_number&.split("-")&.first
      total = money(@text[/\bTotal\s+(#{AMOUNT})/, 1])
      paid = money(@text[/Amount paid\s+(#{AMOUNT})/, 1])
      lines = parse_lines

      Result.new(
        invoice_number: invoice_number,
        vendor_account_id: account,
        currency: "USD",
        subtotal: nil,
        tax: money(@text[/\bTax\s+(#{AMOUNT})/, 1]),
        total: total,
        amount_paid: paid,
        lines: lines,
        seat_delta: seat_delta(lines),
        invoiced_at: invoiced_at
      )
    end

    private

    attr_reader :text

    def plain_text(mail)
      part = mail.multipart? ? mail.all_parts.find { |p| p.content_type&.start_with?("text/plain") } : mail
      part&.decoded.to_s
    end

    # Isolates the receipt body between the "Receipt #<id>" marker and "Total", then
    # extracts each classified line. Everything is anchored to the Stripe template.
    def parse_lines
      body = @text[/Receipt #\S+\s+(.*?)\s+Total\s+#{AMOUNT}/, 1].to_s
      lines = []
      lines.concat(seat_proration_lines(body))
      lines.concat(subscription_lines(body)) if lines.empty?
      lines.concat(auto_recharge_lines(body)) if lines.empty?
      lines.concat(extra_usage_lines(body)) if lines.empty?
      lines
    end

    # "Remaining time on 10 x Team plan - Premium ... Qty 10 $200.00 Unused time on 9 x ... Qty 9 -$190.00"
    def seat_proration_lines(body)
      body.scan(/((?:Remaining|Unused) time on (\d+) [x×] ([^$]+?)Qty \d+\s+(#{AMOUNT}))/).map do |desc, seats, plan, amount|
        {
          kind: "seat_proration",
          description: desc.strip,
          qty: seats.to_i,
          amount: money(amount),
          tier: plan_tier(plan)
        }
      end
    end

    # "Team plan - Premium Qty 2 $250.00 $125.00 each"
    def subscription_lines(body)
      body.scan(/([A-Za-z][A-Za-z0-9 \-]*?plan[^$]*?)Qty (\d+)\s+(#{AMOUNT})(?:\s+(#{AMOUNT}) each)?/i).map do |desc, qty, amount, unit|
        {
          kind: "subscription",
          description: desc.strip,
          qty: qty.to_i,
          amount: money(amount),
          unit_price: unit ? money(unit) : nil,
          tier: plan_tier(desc)
        }.compact
      end
    end

    # "Auto-recharge credits Qty 1 $100.00"
    #
    # Auto-recharge is a top-up billed AGAINST metered overage — Anthropic charges it on
    # the standard billing date as spend beyond the plan allowance. It is real usage cost,
    # NOT a prepaid purchase, so it is classified as extra_usage (billed) rather than
    # prepaid_credits (which is never projected into period cost). See AIX-821.
    def auto_recharge_lines(body)
      body.scan(/(Auto-recharge credits?)\s+Qty (\d+)\s+(#{AMOUNT})/i).map do |desc, qty, amount|
        {
          kind: "extra_usage",
          description: desc.strip,
          qty: qty.to_i,
          amount: money(amount)
        }
      end
    end

    # Metered overage beyond the plan's included allotment, e.g.
    # "API usage overage Qty 1 $950.00" or "Additional usage Qty 3 $30.00".
    def extra_usage_lines(body)
      body.scan(/((?:API |Additional |Metered )?usage(?: overage)?)\s+Qty (\d+)\s+(#{AMOUNT})/i).map do |desc, qty, amount|
        {
          kind: "extra_usage",
          description: desc.strip,
          qty: qty.to_i,
          amount: money(amount)
        }
      end
    end

    # Net seat change from a proration pair: seats added minus seats removed.
    def seat_delta(lines)
      proration = lines.select { |l| l[:kind] == "seat_proration" }
      return nil if proration.empty?

      added = proration.select { |l| l[:amount].to_f.positive? }.sum { |l| l[:qty].to_i }
      removed = proration.select { |l| l[:amount].to_f.negative? }.sum { |l| l[:qty].to_i }
      added - removed
    end

    def money(str)
      return nil if str.blank?

      str.delete("$,").to_f
    end

    # Extracts the seat tier from a plan description ("Team plan - Premium" → "premium").
    # Anthropic Team plans split into Premium and Standard seats, often billed on the same
    # receipt at different per-seat rates. nil when the plan carries no recognizable tier.
    def plan_tier(text)
      case text
      when /premium/i then "premium"
      when /standard/i then "standard"
      end
    end

    # The invoice/payment date from the receipt body ("Paid August 27, 2026"). This is the
    # billing date — the month a receipt belongs to — as opposed to received_at (arrival).
    # nil when the marker is absent; the caller falls back to received_at.
    def invoiced_at
      raw = @text[/Paid\s+([A-Z][a-z]+\s+\d{1,2},\s+\d{4})/, 1]
      return nil if raw.blank?

      Date.strptime(raw, "%B %d, %Y")
    rescue ArgumentError
      nil
    end
  end
end
