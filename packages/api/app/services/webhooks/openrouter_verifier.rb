# frozen_string_literal: true

module Webhooks
  # Verifies the HMAC-SHA256 signature on OpenRouter trace deliveries.
  # Called directly by OpenrouterTracesController; deliberately not registered in
  # SignatureVerifier::VERIFIER_MAP (the generic route resolves by connector_id).
  class OpenrouterVerifier
    SIGNATURE_HEADER = "X-Openrouter-Signature"
    PREFIX = "sha256="

    class << self
      def extract_signature(request)
        request.headers[SIGNATURE_HEADER]
      end

      # Accepts bare hex or "sha256=<hex>" (case-insensitive hex).
      def verify!(payload:, signature:, secret:)
        raise SignatureMissingError, "Missing webhook signature" if signature.blank?
        raise SignatureMissingError, "Missing webhook secret" if secret.blank?

        provided = normalize(signature)
        expected = compute_signature(payload, secret)

        # Both are 64-char hex digests, so secure_compare never short-circuits on length.
        unless provided.bytesize == expected.bytesize &&
               ActiveSupport::SecurityUtils.secure_compare(provided, expected)
          raise SignatureInvalidError, "Invalid webhook signature"
        end

        true
      end

      def compute_signature(payload, secret)
        OpenSSL::HMAC.hexdigest("SHA256", secret, payload.to_s)
      end

      private

      def normalize(signature)
        value = signature.to_s.strip.downcase
        value.delete_prefix(PREFIX)
      end
    end
  end
end
