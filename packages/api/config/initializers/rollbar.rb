Rollbar.configure do |config|
  config.access_token = ENV["ROLLBAR_ACCESS_TOKEN"]
  config.environment = Rails.env
  config.code_version = ENV["APP_VERSION"] || `git rev-parse HEAD`.strip rescue nil
  config.enabled = !Rails.env.local?

  # AIX-714 AC1. The gem default is person_method = 'current_user' with
  # person_id_method = 'id', and Rollbar::Rails::ControllerMethods is mixed into
  # ActionController::API too, so leaving this unset ships the internal user UUID
  # on every request-scoped report.
  #
  # NOTE: this line is belt-and-braces, not the enforcing control. Setting it to
  # nil only works because send(nil) raises TypeError, which ControllerMethods
  # #rollbar_person_data does NOT catch (it rescues NameError) — it survives on a
  # blanket rescue StandardError further out in RequestDataExtractor. The control
  # that actually guarantees AC1 is RollbarPrivacySanitizer removing the person
  # node from the payload. Both are covered by spec/config/rollbar_privacy_spec.rb.
  config.person_method = nil
  config.anonymize_user_ip = true

  config.exception_level_filters.merge!(
    "ActionController::RoutingError" => "ignore",
    # AIX-858. Drop "uninitialized constant <Job>" NameErrors from orphaned
    # Sidekiq jobs (renamed/removed worker left queued in Redis) that retry and
    # flood Rollbar. Scoped to the orphaned case — real NameErrors still report.
    "NameError" => proc { |exception| OrphanedJobNameErrorFilter.level_for(exception) },
    "RedisClient::ReadTimeoutError" => proc { |exception| RedisFetchTimeoutFilter.level_for(exception) },
    # AIX-858. Demote the tool_events dedup PG::OutOfMemory storm to warning so
    # a single failing session-lookup can't flood the error stream (6.5k+ here).
    # Scoped to the OOM cause — other StatementInvalid bugs still report at error.
    "ActiveRecord::StatementInvalid" => proc { |exception| ToolEventOomFilter.level_for(exception) }
  )

  # Domain-specific secrets on top of the gem's built-in scrub_fields/scrub_headers
  # (see rollbar/configuration.rb defaults). Explicit here so coverage doesn't
  # silently depend on gem-default drift.
  config.scrub_fields |= %i[keycloak_sub webhook_secret refresh_token api_token client_secret]
  config.scrub_headers |= [ "X-Api-Key" ]

  # AIX-716. :webhook_token is the sole authenticator for the JWT-excluded
  # OpenRouter trace webhook, so Rollbar must treat it as a credential.
  #
  # Params are in fact already covered on Rack requests: Rollbar's
  # RequestDataExtractor#sensitive_params_list reads
  # env["action_dispatch.parameter_filter"], i.e. Rails' config.filter_parameters,
  # which lists :token — and Scrubbers::Params matches unanchored, so :token
  # already catches webhook_token. That path only exists when a Rack env is
  # present, so reports raised outside a request (Sidekiq, rake, a bare
  # Rollbar.error) get no parameter_filter. Naming the field here closes that gap
  # and stops the coverage depending on an unrelated list.
  # AIX-714 AC3. Deliberate trade-off, do not "fix" the short entries:
  #
  # Scrubbers::Params#build_fields_regex is Regexp.new(fields.join("|"), true) —
  # UNANCHORED and case-insensitive. So `sub` matches any key containing "sub"
  # and `sid` any key containing "sid". That over-redaction is intentional: the
  # ingest and OTLP endpoints accept caller-controlled attribute/metadata key
  # names, so the key space is open and cannot be enumerated. Matching broadly
  # fails closed on exactly the surface where we cannot predict the keys.
  #
  # Two levers, and only one of them works:
  #   - Regexp entries in scrub_fields are SILENTLY DROPPED (build_fields_regex
  #     does find_all { String || Symbol }), so you cannot anchor here.
  #   - scrub_whitelist DOES accept Regexp, and anchors (\A...\z) its String and
  #     Symbol entries -- a Regexp entry is used verbatim and stays UNanchored.
  #     It is the only way to exempt a key, and it wins over scrub_fields.
  #
  # `subproduct` is whitelisted because it is a real ingest metadata key on
  # staging (inert on develop -- it arrives inside the freeform metadata hash,
  # so it is not in permitted_params) that `sub` would otherwise eat. Anchoring
  # means it does NOT cover sub_product/subproducts.
  # spec/config/rollbar_privacy_spec.rb pins the real keys from every live
  # Rollbar call site, so adding a colliding key fails a test instead of silently
  # redacting triage context.
  config.scrub_fields |= %i[email webhook_token user_id sub jti sid]
  # Conversation content (FLOW-fix): the same keys as Rails' filter_parameters, named here
  # too so reports raised outside a request (Sidekiq, Temporal client) are scrubbed as well.
  config.scrub_fields |= CONTENT_PARAMETER_KEYS.map(&:to_sym)
  config.scrub_whitelist |= %i[subproduct]
  config.scrub_headers |= %w[
    Forwarded
    Client-Ip
    True-Client-Ip
    X-Client-Ip
    X-Cluster-Client-Ip
    Fastly-Client-Ip
    Fly-Client-Ip
    X-Forwarded-For
    X-Real-Ip
    Cf-Connecting-Ip
    X-Webhook-Secret
  ]

  # Both handlers are resolved lazily inside the proc so the initializer does not
  # pin an autoloaded constant at boot.
  #
  # ORDER IS LOAD-BEARING. rollbar-3.7.0 Item#transform (item.rb:295-307) rescues
  # a raising handler, logs, and then BREAKs out of the handler list — every later
  # handler is skipped and the payload ships as-is. The sanitizer runs first and
  # is fail-closed (its rescue replaces the whole payload with a minimal safe one),
  # so a failure here cannot leave an unredacted payload for the scrubber to miss.

  # AIX-714. scrub_fields is key-name matching. It never inspects exception
  # message text at all, and for Sidekiq it only reaches KEYED job params (via
  # Rollbar::Sidekiq.job_scope -> scrub_params in the gem's sidekiq plugin) --
  # an un-keyed positional args array gives it nothing to match on. A transform
  # is the only hook that reaches either surface. Strips the person node, blanks
  # exception message/description across body.trace and body.trace_chain, and
  # blanks Sidekiq job args.
  config.transform << proc { |options| RollbarPrivacySanitizer.call(options) }

  # AIX-716. The URL is a different problem, and scrub_fields cannot solve it
  # at all: Rollbar::Scrubbers::URL#filter rewrites only uri.user, uri.password
  # and uri.query, and its field matcher is anchored (^field$). The token is a
  # *path* segment, so a transform is the only hook that runs late enough to
  # rewrite request.url before transmission.
  config.transform << proc { |options| RollbarCredentialPathScrubber.call(options) }

  # AIX-858. Scrub raw binary (gzip) request bodies rollbar-gem stores verbatim
  # when it can't JSON-parse them, else JSON.generate trips the failsafe on the
  # ASCII-8BIT bytes. Runs last to catch anything an earlier transform surfaces.
  config.transform << proc { |options| RollbarBinaryBodyScrubber.call(options) }
end
