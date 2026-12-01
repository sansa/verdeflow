# Which outgoing mail configuration applies right now, resolved at send time so
# a change in the admin UI takes effect without a restart:
#
#   1. "database"    - settings a system admin saved in the UI (MailSetting)
#   2. "credentials" - SMTP from the environment's Rails credentials (config/initializers/mail_delivery.rb)
#   3. "none"        - no SMTP configured
#
# Under the test delivery method nothing is redirected to a real server.
class OutgoingMail
  Resolved = Struct.new(:source, :from, :smtp, keyword_init: true) do
    # Whether a delivery is attempted at all.
    def delivers? = source == "database" || ActionMailer::Base.perform_deliveries

    # Whether a delivery error would surface, so a success can be reported as sent.
    def confirms? = source == "database" || ActionMailer::Base.raise_delivery_errors
  end

  def self.current
    setting = MailSetting.current
    if setting
      Resolved.new(source: "database", from: setting.from_address, smtp: setting.smtp_settings)
    else
      credentials_smtp = VerdeflowMailSettings.smtp(Rails.application.credentials.smtp)
      Resolved.new(source: credentials_smtp ? "credentials" : "none", from: Rails.configuration.x.mail_from, smtp: credentials_smtp)
    end
  end

  # Points a built message at the saved settings (SMTP, raise errors, deliver).
  def self.apply!(message, resolved = current)
    return message unless resolved.source == "database"
    return message if ActionMailer::Base.delivery_method == :test

    message.delivery_method(Mail::SMTP, resolved.smtp)
    message.perform_deliveries = true
    message.raise_delivery_errors = true
    message
  end
end
