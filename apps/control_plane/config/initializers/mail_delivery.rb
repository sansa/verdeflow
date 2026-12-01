# Fallback outgoing mail settings for invitations and password resets. Settings
# saved by a system admin in the UI (MailSetting) take precedence at send time
# (see OutgoingMail); this applies when none are saved.
#
# Secrets live in the environment's Rails credentials, never in code or plain
# environment variables (bin/rails credentials:edit --environment <env>):
#
#   smtp:
#     address: smtp.lab.example      # enables SMTP delivery when set
#     port: 587                      # default 587 (STARTTLS)
#     user_name: mailer              # optional
#     password: ...                  # optional
#     authentication: plain          # plain | login | cram_md5 (default plain with a user_name)
#     domain: lab.example            # optional HELO domain
#   mail_from: "VerdeFlow <no-reply@lab.example>"
#
# With SMTP configured, delivery errors are raised so the app can report an
# invitation email as sent or failed. Without it, production does not attempt
# delivery (invitations then report "unconfirmed" and the link is shared by
# hand); development keeps its own settings unless SMTP is configured.
module VerdeflowMailSettings
  DEFAULT_FROM = "VerdeFlow <no-reply@verdeflow.local>".freeze
  AUTHENTICATIONS = %w[plain login cram_md5].freeze

  # SMTP settings from a credentials-style hash, or nil when no address is set.
  def self.smtp(source)
    source = (source || {}).to_h.transform_keys(&:to_s)
    address = source["address"].to_s.strip
    return nil if address.empty?

    username = source["user_name"].to_s.strip
    settings = { address: address, port: Integer(source.fetch("port", 587)), enable_starttls_auto: true }
    settings[:domain] = source["domain"].to_s.strip if source["domain"].to_s.strip != ""
    unless username.empty?
      authentication = source.fetch("authentication", "plain").to_s
      raise ArgumentError, "unsupported SMTP authentication #{authentication}" unless AUTHENTICATIONS.include?(authentication)

      settings.merge!(user_name: username, password: source["password"].to_s, authentication: authentication.to_sym)
    end
    settings
  end

  def self.from(value)
    value.to_s.strip.empty? ? DEFAULT_FROM : value.to_s.strip
  end
end

Rails.application.configure do
  credentials = Rails.application.credentials
  config.x.mail_from = VerdeflowMailSettings.from(credentials.mail_from)
  next if Rails.env.test?

  ui = URI.parse(config.x.ui_url.to_s) rescue nil
  config.action_mailer.default_url_options = { host: ui.host, port: ui.port, protocol: ui.scheme }.compact if ui&.host

  if (smtp = VerdeflowMailSettings.smtp(credentials.smtp))
    config.action_mailer.delivery_method = :smtp
    config.action_mailer.smtp_settings = smtp
    config.action_mailer.perform_deliveries = true
    config.action_mailer.raise_delivery_errors = true
  elsif Rails.env.production?
    config.action_mailer.perform_deliveries = false
  end
end
