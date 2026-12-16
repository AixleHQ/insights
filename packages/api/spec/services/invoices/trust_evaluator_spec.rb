# frozen_string_literal: true

require "rails_helper"

RSpec.describe Invoices::TrustEvaluator do
  def mail_with(auth_results: nil, received_spf: nil, from: "billing@anthropic.com")
    Mail.new do
      from from
      to "invoices+token@invoices.test"
      subject "Invoice"
      body "body"
    end.tap do |m|
      # Mail collapses repeated assignment, so allow an array to add multiple headers.
      Array(auth_results).each { |v| m.header["Authentication-Results"] = v } if auth_results
      m["Received-SPF"] = received_spf if received_spf
    end
  end

  describe ".call" do
    it "marks a DKIM-aligned message as verified" do
      mail = mail_with(auth_results: "mx.google.com; dkim=pass header.d=anthropic.com; spf=pass; dmarc=pass")
      result = described_class.call(mail)

      expect(result.dkim_pass).to be(true)
      expect(result.spf_pass).to be(true)
      expect(result.dmarc_pass).to be(true)
      expect(result.trust).to eq("verified")
    end

    it "treats SPF-only pass (DKIM/DMARC failing) as forwarded" do
      # Classic forward: the forwarder's SPF passes, but the vendor's DKIM/DMARC do not align.
      mail = mail_with(auth_results: "mx.google.com; dkim=fail; spf=pass; dmarc=fail")
      result = described_class.call(mail)

      expect(result.dkim_pass).to be(false)
      expect(result.spf_pass).to be(true)
      expect(result.trust).to eq("forwarded")
    end

    it "is verified when only DMARC passes" do
      mail = mail_with(auth_results: "mx; dmarc=pass")
      expect(described_class.call(mail).trust).to eq("verified")
    end

    it "falls back to Received-SPF when Authentication-Results is absent" do
      mail = mail_with(received_spf: "pass (google.com: domain of billing@anthropic.com designates ... as permitted sender)")
      result = described_class.call(mail)

      expect(result.spf_pass).to be(true)
      expect(result.trust).to eq("forwarded") # spf only, no dkim/dmarc alignment
    end

    it "returns unverified with nil flags when no auth headers are present" do
      result = described_class.call(mail_with)

      expect(result.dkim_pass).to be_nil
      expect(result.spf_pass).to be_nil
      expect(result.dmarc_pass).to be_nil
      expect(result.trust).to eq("unverified")
    end

    it "is unverified when everything fails" do
      mail = mail_with(auth_results: "mx; dkim=fail; spf=fail; dmarc=fail")
      expect(described_class.call(mail).trust).to eq("unverified")
    end

    it "downgrades a DKIM pass from an unexpected sender to forwarded" do
      # Signed and aligned, but From is not a known vendor — must not reach verified.
      mail = mail_with(auth_results: "mx; dkim=pass; dmarc=pass", from: "attacker@evil.example")
      expect(described_class.call(mail).trust).to eq("forwarded")
    end

    it "treats a vendor subdomain as a verified origin" do
      mail = mail_with(auth_results: "mx; dkim=pass", from: "receipts@billing.anthropic.com")
      expect(described_class.call(mail).trust).to eq("verified")
    end

    context "with INBOUND_AUTHSERV_ID configured" do
      before { stub_const("ENV", ENV.to_h.merge("INBOUND_AUTHSERV_ID" => "mx.insights.example.com")) }

      it "honours only the header stamped by our authserv-id" do
        mail = mail_with(auth_results: "mx.insights.example.com; dkim=pass; dmarc=pass")
        expect(described_class.call(mail).trust).to eq("verified")
      end

      it "ignores a sender-forged Authentication-Results with a different authserv-id" do
        # The attacker injects their own verdict under a foreign authserv-id; it must
        # not be honoured, so with no trusted header the message is unverified.
        mail = mail_with(auth_results: "evil.attacker.example; dkim=pass; dmarc=pass")
        expect(described_class.call(mail).trust).to eq("unverified")
      end

      it "honours our header even when a forged one is also present" do
        mail = mail_with(auth_results: [
          "evil.attacker.example; dkim=pass; dmarc=pass",
          "mx.insights.example.com; dkim=fail; spf=fail; dmarc=fail"
        ])
        expect(described_class.call(mail).trust).to eq("unverified")
      end
    end
  end
end
