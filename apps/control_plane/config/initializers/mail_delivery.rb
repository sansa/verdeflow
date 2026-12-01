# Outgoing mail (invitations, password resets), configured from the environment
# so no credentials live in the repository:
#
#   VERDEFLOW_SMTP_ADDRESS   SMTP host; enables SMTP delivery when set
#   VERDEFLOW_SMTP_PORT      default 587
#   VERDEFLOW_SMTP_USERNAME  / VERDEFLOW_SMTP_PASSWORD   optional credentials
#   VERDEFLOW_SMTP_AUTHENTICATION  plain | login | cram_md5 (default plain when a username is set)
#   VERDEFLOW_SMTP_DOMAIN    HELO domain (optional)
#   VERDEFLOW_MAIL_FROM      sender, e.g. "VerdeFlow <no-reply@lab.example>"
#
# With SMTP configured, delivery errors are raised so the app can report an
# invitation email as sent or failed. Without it, production does not attempt
# delivery (invitations then report "unconfirmed" and the link is shared by
# hand); development keeps its own settings unless SMTP is configured.
module VerdeflowMailSettings
  DEFAULT_FROM = "VerdeFlow <no-reply@verdeflow.local>".freeze

  def self.smtp(env)
    address = env["VERDEFLOW_SMTP_ADDRESS"].to_s.strip
    return nil if address.empty?

    username = env["VERDEFLOW_SMTP_USERNAME"].to_s.strip
    settings = { address: address, port: Integer(env.fetch("VERDEFLOW_SMTP_PORT", "587")), enable_starttls_auto: true }
    settings[:domain] = env["VERDEFLOW_SMTP_DOMAIN"] if env["VERDEFLOW_SMTP_DOMAIN"].to_s.strip != ""
    unless username.empty?
      settings[:user_name] = username
      settings[:password] = env["VERDEFLOW_SMTP_PASSWORD"].to_s
      settings[:authentication] = env.fetch("VERDEFLOW_SMTP_AUTHENTICATION", "plain").to_sym
    end
    settings
  end

  def self.from(env)
    env["VERDEFLOW_MAIL_FROM"].to_s.strip.empty? ? DEFAULT_FROM : env["VERDEFLOW_MAIL_FROM"].strip
  end
end

Rails.application.configure do
  config.x.mail_from = VerdeflowMailSettings.from(ENV)
  next if Rails.env.test?

  ui = URI.parse(config.x.ui_url.to_s) rescue nil
  config.action_mailer.default_url_options = { host: ui.host, port: ui.port, protocol: ui.scheme }.compact if ui&.host

  if (smtp = VerdeflowMailSettings.smtp(ENV))
    config.action_mailer.delivery_method = :smtp
    config.action_mailer.smtp_settings = smtp
    config.action_mailer.perform_deliveries = true
    config.action_mailer.raise_delivery_errors = true
  elsif Rails.env.production?
    config.action_mailer.perform_deliveries = false
  end
end
