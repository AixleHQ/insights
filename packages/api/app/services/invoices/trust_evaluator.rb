# frozen_string_literal: true

module Invoices
  # Evaluates the origin authenticity of an inbound invoice email from its
  # Authentication-Results (RFC 8601) / Received-SPF headers, and derives a
  # `trust` posture used downstream to decide whether a projected cost is trusted
  # or held for review.
  #
  # Trust is ADVISORY, never a gate: a forwarded genuine invoice (SPF passes for
  # the forwarder, DKIM/DMARC do not align) must still ingest — it is just flagged
  # `forwarded` so it can be held out of billed cost until reviewed. See AIX-821.
  #
  #   verified   — DKIM or DMARC passed AND the From domain is a known vendor
  #                (the vendor's own signature/alignment held, for the right sender)
  #   forwarded  — only SPF passed, or auth passed for an unexpected sender
  #                (typical of an auto-forward through a mailbox)
  #   unverified — nothing passed, or no auth headers were asserted at all
  #
  # SECURITY: Authentication-Results is sender-controllable. A forged message can
  # carry its own `Authentication-Results: dkim=pass`. We therefore trust ONLY the
  # header stamped by our own receiving MTA, identified by its authserv-id
  # (INBOUND_AUTHSERV_ID). An RFC 8601 compliant MTA strips inbound
  # Authentication-Results bearing its own authserv-id before adding its verdict,
  # so a header matching our authserv-id can only have come from us. When no
  # authserv-id is configured (dev/test), every header is honoured — never set this
  # up without INBOUND_AUTHSERV_ID in production. `verified` additionally requires
  # the From domain to be a recognized vendor so a signed message from an unrelated
  # domain cannot pass the billing gate. See AIX-821 PR review.
  class TrustEvaluator
    Result = Data.define(:dkim_pass, :spf_pass, :dmarc_pass, :trust)

    TRUST_VERIFIED  = "verified"
    TRUST_FORWARDED = "forwarded"
    TRUST_UNVERIFIED = "unverified"

    # From domains whose DKIM/DMARC alignment we accept as a genuine vendor origin.
    # Anthropic receipts are generated and sent by Stripe on Anthropic's behalf.
    DEFAULT_VERIFIED_FROM_DOMAINS = %w[anthropic.com stripe.com].freeze

    def self.call(mail)
      new(mail).call
    end

    def initialize(mail)
      @mail = mail
    end

    def call
      dkim  = method_result("dkim")
      dmarc = method_result("dmarc")
      spf   = method_result("spf") || received_spf_result

      Result.new(dkim_pass: dkim, spf_pass: spf, dmarc_pass: dmarc, trust: derive_trust(dkim, spf, dmarc))
    end

    private

    attr_reader :mail

    # Parses `<method>=<result>` tokens out of the Authentication-Results headers we
    # trust (see #trusted_auth_results). Returns true on pass, false on an explicit
    # non-pass, nil when the method is not asserted at all (unknown ≠ fail).
    def method_result(method)
      values = trusted_auth_results
      return nil if values.empty?

      token = values.join("; ").downcase.scan(/#{method}\s*=\s*(\w+)/).flatten.first
      return nil if token.nil?

      token == "pass"
    end

    # The Authentication-Results headers stamped by our own ingress. When an
    # authserv-id is configured, keep only headers whose authserv-id matches ours —
    # anything else is sender-supplied and must not influence trust. Without a
    # configured authserv-id (dev/test) fall back to every header.
    def trusted_auth_results
      all = header_values("Authentication-Results")
      if authserv_id.blank?
        warn_missing_authserv_id_in_production
        return all
      end

      all.select { |v| v.strip.downcase.start_with?("#{authserv_id};", "#{authserv_id} ;") }
    end

    def authserv_id
      @authserv_id ||= ENV["INBOUND_AUTHSERV_ID"].to_s.strip.downcase
    end

    # Without a configured authserv-id the anti-spoofing filter is inert (every
    # Authentication-Results header is honoured). That is acceptable in dev/test but a
    # real gap in production, so surface it loudly — once per process to avoid log spam.
    def warn_missing_authserv_id_in_production
      return unless Rails.env.production?
      return if self.class.instance_variable_get(:@warned_missing_authserv_id)

      Rails.logger.warn(
        "[Invoices::TrustEvaluator] INBOUND_AUTHSERV_ID is not set — invoice trust is " \
        "derived from UNVERIFIED sender-supplied Authentication-Results headers. Set it to " \
        "our receiving MTA's authserv-id to enable spoofing protection (AIX-821)."
      )
      self.class.instance_variable_set(:@warned_missing_authserv_id, true)
    end

    # Fallback for providers that only stamp a standalone Received-SPF header.
    def received_spf_result
      value = header_values("Received-SPF").first
      return nil if value.blank?

      value.strip.downcase.start_with?("pass") ? true : false
    end

    def header_values(name)
      Array(mail[name]).map { |h| h.respond_to?(:value) ? h.value : h.to_s }
    end

    def derive_trust(dkim, spf, dmarc)
      return TRUST_VERIFIED if (dkim || dmarc) && from_domain_verified?
      return TRUST_FORWARDED if dkim || dmarc || spf

      TRUST_UNVERIFIED
    end

    # True when the From domain is a recognized vendor. A passing DKIM/DMARC for an
    # unexpected sender (e.g. an attacker's own aligned domain) must not reach
    # `verified` — it is at most `forwarded` until a human vouches for it.
    def from_domain_verified?
      from = mail.from&.first.to_s.downcase
      domain = from.split("@").last.to_s
      return false if domain.blank?

      verified_from_domains.any? { |allowed| domain == allowed || domain.end_with?(".#{allowed}") }
    end

    def verified_from_domains
      configured = ENV["INVOICE_VERIFIED_FROM_DOMAINS"].to_s.split(",").map { |d| d.strip.downcase }.reject(&:blank?)
      configured.presence || DEFAULT_VERIFIED_FROM_DOMAINS
    end
  end
end
