# Outgoing mail settings for system admins (browser session): view, save, remove
# (falling back to the credentials configuration), and send a test email. The
# SMTP password is write-only: never returned, kept when left blank, cleared
# only on request. Changes are audited without any settings values.
class Api::Admin::MailSettingsController < Api::BaseController
  FIELDS = %w[smtp_address smtp_port enable_starttls smtp_username smtp_authentication smtp_domain from_address].freeze

  before_action :require_browser_session!
  before_action :require_system_admin!
  rate_limit to: 5, within: 1.minute, only: :send_test,
    with: -> { render json: { error: "rate_limited" }, status: :too_many_requests }

  def show
    render json: settings_json
  end

  def update
    setting = MailSetting.current || MailSetting.new
    attrs = params.permit(*FIELDS).to_h
    attrs["smtp_authentication"] = nil if attrs.key?("smtp_authentication") && attrs["smtp_authentication"].blank?
    setting.assign_attributes(attrs)
    if ActiveModel::Type::Boolean.new.cast(params[:clear_password])
      setting.smtp_password = nil
    elsif params[:smtp_password].present?
      setting.smtp_password = params[:smtp_password].to_s
    end
    setting.updated_by = Current.user
    setting.save!
    audit("mail_settings:update")
    render json: settings_json
  end

  def destroy
    MailSetting.current&.destroy!
    audit("mail_settings:destroy")
    render json: settings_json
  end

  # POST /api/admin/mail_settings/test {to}
  def send_test
    to = params.require(:to).to_s.strip
    unless to.match?(URI::MailTo::EMAIL_REGEXP)
      return render json: { error: "invalid_record", details: [ "Send to must be an email address" ] }, status: :unprocessable_entity
    end

    outgoing = OutgoingMail.current
    return render json: { status: "not_configured", source: outgoing.source } unless outgoing.delivers?

    AdminMailer.test_email(to).deliver_now
    audit("mail_settings:test")
    render json: { status: outgoing.confirms? ? "sent" : "unconfirmed", source: outgoing.source }
  rescue StandardError => error
    message = scrub(error.message, outgoing)
    Rails.logger.warn("test email failed: #{error.class}: #{message}")
    render json: { status: "failed", source: outgoing&.source, error: "#{error.class.name.demodulize}: #{message}" }
  end

  private
    def require_system_admin!
      return true if Current.user&.system_admin? && !Current.user.disabled?

      render json: { error: "not_found" }, status: :not_found
      false
    end

    def audit(action)
      AuditEvent.record!(actor: Current.user, project: nil, action: action, outcome: "allowed",
        resource: MailSetting.current, ip_address: request.remote_ip)
    end

    # Never echo a password back, even if a server includes it in an error.
    def scrub(text, outgoing)
      password = outgoing&.smtp&.dig(:password).to_s
      text = text.to_s.gsub(password, "[FILTERED]") if password.length >= 4
      text.truncate(300)
    end

    def settings_json
      setting = MailSetting.current
      credentials_smtp = VerdeflowMailSettings.smtp(Rails.application.credentials.smtp)
      {
        source: OutgoingMail.current.source,
        settings: setting && setting.slice(*FIELDS).merge(
          "password_set" => setting.password_set?, "password_readable" => setting.password_readable?,
          "updated_by" => setting.updated_by&.email_address, "updated_at" => setting.updated_at
        ),
        credentials: { configured: credentials_smtp.present?, smtp_address: credentials_smtp&.dig(:address),
          from_address: Rails.configuration.x.mail_from }
      }
    end
end
