require "jwt"
require "net/http"
require "json"
require_relative "../../lib/keycloak/jwt_verifier"

class JwtAuth
  class AuthError < StandardError; end
  class TokenExpiredError < AuthError; end
  class InvalidTokenError < AuthError; end

  EXCLUDED_PATHS = [
    "/health",
    "/api/v1/health",
    "/up",
    "/admin",
    "/api/internal",
    "/api/v1/ingest",
    "/api/v1/projects/lookup",
    "/rails/active_storage",
    # Inbound-email ingress (provider invoices → InvoicesMailbox). The mail provider
    # POSTs raw MIME authenticated with the Action Mailbox ingress password (HTTP
    # Basic for relay/postmark/sendgrid; provider signature for amazon SES), never a
    # Bearer JWT — so it must bypass this middleware or no mail can ever be delivered.
    # Transport auth is enforced downstream by ActionMailbox::BaseController#password
    # (RAILS_INBOUND_EMAIL_PASSWORD / credentials.action_mailbox.ingress_password).
    "/rails/action_mailbox",
    # OTEL ingest (logs/metrics/traces). OtelController does its own ingest-token auth +
    # connector check + rate limiting, so no Bearer JWT applies. NOTE: excluded_path?
    # matches this prefix AND anything under /api/v1/otel/*. Any future path added under
    # this prefix bypasses JWT auth automatically — verify that is intentional (and that
    # the controller enforces its own auth) before adding it.
    "/api/v1/otel",
    "/partner/v1"
  ].freeze

  EXCLUDED_PATTERNS = [
    /\A\/api\/v1\/invitations\/(?!check\z)[^\/]+\z/,
    /\A\/api\/v1\/webhooks\/openrouter_traces\/[^\/]+\z/,
    # Generic provider webhook receiver (github/gitlab/bitbucket/jira/linear) — external
    # providers authenticate via an HMAC/token signature header (see
    # Api::V1::WebhooksController#verify_signature!), never a Bearer JWT. Without this, no
    # real webhook delivery can ever reach the controller.
    # NOTE: this regex excludes ANY two-segment path under /api/v1/webhooks/. Any future
    # webhook endpoint added under this prefix bypasses JWT auth automatically — verify
    # that is intentional before adding it here.
    /\A\/api\/v1\/webhooks\/[^\/]+\/[^\/]+\z/
  ].freeze

  def initialize(app)
    @app = app
  end

  def call(env)
    request = Rack::Request.new(env)

    if excluded_path?(request.path)
      return @app.call(env)
    end

    if env["jwt.claims"]
      return @app.call(env)
    end

    token = extract_token(request)

    if token.nil?
      return unauthorized_response("Missing authorization token")
    end

    auth_result = authenticate(token)
    return auth_result if rack_response?(auth_result)

    env.merge!(auth_result)
    # Deliberately outside the authenticate rescue block — a downstream
    # exception (controller, model, ...) must surface as its own error
    # response, not get relabeled as an auth failure (AIX-465).
    @app.call(env)
  end

  private

  # Returns either an env-attributes hash (success) or a Rack response
  # tuple (failure) — never raises.
  def authenticate(token)
    impersonation_claims = ImpersonationService.decode_token(token)
    if impersonation_claims
      if ImpersonationService.revoked?(impersonation_claims["jti"])
        Rails.logger.warn("[JwtAuth] Impersonation token has been revoked (jti=#{impersonation_claims['jti']})")
        return unauthorized_response("Impersonation token has been revoked")
      end

      # AIX-370: the impersonated user's email is PII and is logged on every request for
      # the whole session. The impersonator id preserves the security-relevant signal — that
      # an admin acted as someone else — without naming either party.
      Rails.logger.info("[JwtAuth] Impersonation token validated (impersonator_id=#{impersonation_claims['impersonator_id']})")
      return {
        "jwt.claims" => impersonation_claims,
        "jwt.token" => token,
        "jwt.impersonation" => true,
        "jwt.impersonator_id" => impersonation_claims["impersonator_id"],
        "jwt.impersonator_email" => impersonation_claims["impersonator_email"]
      }
    end

    Rails.logger.debug("[JwtAuth] Validating Keycloak token...")
    begin
      unverified = JWT.decode(token, nil, false).first
      Rails.logger.debug("[JwtAuth] Token claims: #{unverified.keys.join(', ')}")
    rescue => e
      Rails.logger.debug("[JwtAuth] Could not decode token for debugging: #{e.message}")
    end

    claims = validate_token(token)
    # AIX-370: deliberately logs nothing on the success path. This runs on every
    # authenticated request, and the line here used to write the user's email — PII at
    # request volume, in a channel filter_parameters cannot scrub (it matches keys in a
    # parameter hash, never an interpolated log string). Nothing consumed the line: no
    # dashboard, alert or runbook referenced it, and Rails already logs the request itself.
    { "jwt.claims" => claims, "jwt.token" => token }
  rescue TokenExpiredError
    Rails.logger.warn("[JwtAuth] Token expired #{token_ref(token)}")
    unauthorized_response("Token has expired")
  rescue InvalidTokenError => e
    Rails.logger.warn("[JwtAuth] Invalid token: #{e.message} #{token_ref(token)}")
    unauthorized_response("Invalid token: #{e.message}")
  rescue JWT::DecodeError => e
    Rails.logger.warn("[JwtAuth] Token decode error: #{e.message}")
    unauthorized_response("Token decode error: #{e.message}")
  rescue => e
    Rails.logger.error("[JwtAuth] Unexpected error: #{e.class} - #{e.message} #{token_ref(token)}")
    Rails.logger.error(e.backtrace.first(5).join("\n"))
    Rollbar.error(e, context: "jwt_auth_unexpected")
    unauthorized_response("Authentication failed")
  end

  def rack_response?(result)
    result.is_a?(Array) && result.size == 3
  end

  def excluded_path?(path)
    return true if EXCLUDED_PATHS.any? { |excluded| path == excluded || path.start_with?("#{excluded}/") }
    return true if EXCLUDED_PATTERNS.any? { |pattern| path.match?(pattern) }
    false
  end

  def extract_token(request)
    auth_header = request.env["HTTP_AUTHORIZATION"]
    return nil unless auth_header

    scheme, token = auth_header.split(" ", 2)
    return nil unless scheme&.downcase == "bearer" && token.present?

    token
  end

  def validate_token(token)
    header = JWT.decode(token, nil, false).last
    kid = header["kid"]

    public_key = Keycloak::JwtVerifier.resolve_key(kid)
    raise InvalidTokenError, "Key not found: #{kid}" unless public_key

    options = {
      algorithm: "RS256",
      verify_iss: true,
      iss: Keycloak.configuration.issuer,
      verify_aud: true,
      aud: Keycloak.configuration.audience,
      verify_expiration: true
    }

    decoded = JWT.decode(token, public_key, true, options)
    claims = decoded.first

    validate_claims!(claims)
    claims
  rescue JWT::ExpiredSignature
    raise TokenExpiredError, "Token has expired"
  rescue JWT::InvalidIssuerError
    raise InvalidTokenError, "Invalid issuer"
  rescue JWT::InvalidAudError
    raise InvalidTokenError, "Invalid audience"
  rescue Keycloak::JwtVerifier::VerificationError => e
    raise InvalidTokenError, e.message
  rescue JWT::DecodeError => e
    raise InvalidTokenError, e.message
  end

  def validate_claims!(claims)
    unless claims["email"].present?
      raise InvalidTokenError, "Missing required claim: email"
    end

    unless claims["sub"].present?
      claims["sub"] = claims["preferred_username"] || claims["email"]
      Rails.logger.debug("[JwtAuth] Using fallback sub: #{claims['sub']}")
    end

    if claims["nbf"] && Time.now.to_i < claims["nbf"]
      raise InvalidTokenError, "Token not yet valid"
    end
  end

  # Correlation reference from the UNVERIFIED token claims — logged on auth failure so a
  # Rails-side rejection can be cross-referenced against Keycloak's Events log. Decodes
  # without verifying and never logs the raw token; returns "" if the token can't be read.
  #
  # AIX-370 kept this deliberately, and the distinction is worth stating because it looks
  # inconsistent at a glance with the same ticket adding `keycloak_sub` to filter_parameters:
  #   - This runs on FAILURE paths only, not per request, so it is not written at request volume.
  #   - It carries no email or name — sub/sid/jti are opaque, and sid/jti are what make a
  #     rejection traceable to a specific Keycloak session and token.
  #   - Dropping it would leave auth failures uninvestigable, which is the observability the
  #     ticket is meant to preserve, not destroy.
  # If this is ever moved onto a success path, it becomes per-request identity logging and the
  # trade-off above no longer holds.
  def token_ref(token)
    return "" if token.nil?

    claims = JWT.decode(token, nil, false).first
    "(sub=#{claims['sub']} sid=#{claims['sid']} jti=#{claims['jti']})"
  rescue StandardError
    ""
  end

  def unauthorized_response(message)
    body = { error: "Unauthorized", message: message }.to_json
    [
      401,
      { "Content-Type" => "application/json", "WWW-Authenticate" => "Bearer" },
      [ body ]
    ]
  end
end
