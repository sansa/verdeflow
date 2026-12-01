require_relative "boot"

require "rails/all"

# Require the gems listed in Gemfile, including any gems
# you've limited to :test, :development, or :production.
Bundler.require(*Rails.groups)

module ControlPlane
  class Application < Rails::Application
    # Initialize configuration defaults for originally generated Rails version.
    config.load_defaults 8.1
    config.api_only = true

    # Base URL of the web UI, for links sent to people (invitations).
    config.x.ui_url = ENV.fetch("VERDEFLOW_UI_URL", "http://localhost:5173")

    # Coordination watchdog (#36): a running agent attempt is failed once no
    # participant has reported for its measurement window plus this grace; an
    # attempt that never starts is failed after the ready timeout.
    config.x.watchdog_grace_s = Float(ENV.fetch("VERDEFLOW_WATCHDOG_GRACE_S", "120"))
    config.x.watchdog_ready_timeout_s = Float(ENV.fetch("VERDEFLOW_WATCHDOG_READY_TIMEOUT_S", "600"))
    # A participant that has sent heartbeats is silent once none arrived for this long.
    config.x.watchdog_heartbeat_timeout_s = Float(ENV.fetch("VERDEFLOW_WATCHDOG_HEARTBEAT_TIMEOUT_S", "30"))
    config.active_record.schema_format = :sql

    # The React browser client uses revocable Rails sessions. API-only Rails
    # omits cookie middleware by default, so add it explicitly for CSRF state.
    config.session_store :cookie_store, key: "_verdeflow_session", same_site: :lax, httponly: true
    config.middleware.use ActionDispatch::Cookies
    config.middleware.use config.session_store, config.session_options

    # Please, add to the `ignore` list any other `lib` subdirectories that do
    # not contain `.rb` files, or that should not be reloaded or eager loaded.
    # Common ones are `templates`, `generators`, or `middleware`, for example.
    config.autoload_lib(ignore: %w[assets tasks])

    # Packwerk packages use ordinary Zeitwerk autoload roots. Domain code is
    # added to these directories in issue-linked slices.
    Dir.glob(Rails.root.join("packages/*/app/models")).each do |path|
      config.autoload_paths << path
      config.eager_load_paths << path
    end

    # Configuration for the application, engines, and railties goes here.
    #
    # These settings can be overridden in specific environments using the files
    # in config/environments, which are processed later.
    #
    # config.time_zone = "Central Time (US & Canada)"
    # config.eager_load_paths << Rails.root.join("extras")
  end
end
