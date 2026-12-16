# frozen_string_literal: true

# Insert the guard directly below Rollbar's middleware: runs before controllers,
# still wrapped by Rollbar. Falls back to appending if Rollbar isn't loaded.
require_relative "../../app/middleware/rollbar_binary_body_guard"

if defined?(Rollbar::Middleware::Rails::RollbarMiddleware)
  Rails.application.config.middleware.insert_after(
    Rollbar::Middleware::Rails::RollbarMiddleware,
    RollbarBinaryBodyGuard
  )
else
  Rails.application.config.middleware.use RollbarBinaryBodyGuard
end
