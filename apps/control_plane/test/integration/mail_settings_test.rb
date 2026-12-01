require "test_helper"

# Outgoing mail settings from the admin UI (#95): system admins save SMTP and
# sender settings that apply at send time; the password is encrypted with
# Active Record encryption (keys in credentials) and never returned.
class MailSettingsTest < ActionDispatch::IntegrationTest
  PASSWORD = "a-very-long-secret".freeze
  SMTP_SECRET = "smtp-pass-5f3a9".freeze

  setup do
    @admin = User.create!(email_address: "mail-admin@example.test", password: PASSWORD, system_admin: true)
    @operator = User.create!(email_address: "mail-operator@example.test", password: PASSWORD, lab_operator: true)
    ActionMailer::Base.deliveries.clear
  end

  def body = JSON.parse(response.body)

  def csrf
    get api_csrf_path
    { "X-CSRF-Token" => JSON.parse(response.body).fetch("csrf_token") }
  end

  def sign_in(user)
    post api_session_path, params: { email_address: user.email_address, password: PASSWORD }, headers: csrf, as: :json
    assert_response :created
  end

  def save(**attrs)
    patch api_admin_mail_settings_path, params: attrs, headers: csrf, as: :json
  end

  def valid_settings
    { smtp_address: "smtp.lab.example", smtp_port: 2525, enable_starttls: true, smtp_username: "mailer",
      smtp_password: SMTP_SECRET, smtp_authentication: "login", smtp_domain: "lab.example",
      from_address: "Lab <no-reply@lab.example>" }
  end

  test "with nothing saved the settings show the fallback source" do
    sign_in(@admin)
    get api_admin_mail_settings_path
    assert_response :success
    assert_nil body["settings"]
    assert_includes %w[credentials none], body["source"]
    assert body.key?("credentials")
  end

  test "an admin saves settings; the password is encrypted, write-only, and audited without values" do
    sign_in(@admin)
    save(**valid_settings)
    assert_response :success
    assert_equal "database", body["source"]
    assert_equal "smtp.lab.example", body.dig("settings", "smtp_address")
    assert body.dig("settings", "password_set")
    assert_not_includes response.body, SMTP_SECRET

    setting = MailSetting.current
    assert_equal SMTP_SECRET, setting.smtp_password
    raw = MailSetting.connection.select_value("SELECT smtp_password FROM mail_settings")
    assert_not_includes raw, SMTP_SECRET, "stored encrypted"
    assert_not_includes setting.to_json, SMTP_SECRET
    assert_equal "mail-admin@example.test", body.dig("settings", "updated_by")

    event = AuditEvent.find_by!(action: "mail_settings:update")
    assert_not_includes event.attributes.values.map(&:to_s).join, SMTP_SECRET
  end

  test "a blank password keeps the stored one; clearing it is explicit" do
    sign_in(@admin)
    save(**valid_settings)
    save(**valid_settings.merge(smtp_password: "", smtp_port: 587))
    assert_equal SMTP_SECRET, MailSetting.current.smtp_password
    assert_equal 587, MailSetting.current.smtp_port

    save(**valid_settings.except(:smtp_password, :smtp_username, :smtp_authentication), smtp_username: "", smtp_authentication: "", clear_password: true)
    assert_response :success
    assert_nil MailSetting.current.smtp_password
    assert_equal false, body.dig("settings", "password_set")
  end

  test "invalid settings are refused and nothing is saved" do
    sign_in(@admin)
    save(**valid_settings.merge(smtp_port: 70_000))
    assert_response :unprocessable_entity
    save(**valid_settings.merge(from_address: "not an address"))
    assert_response :unprocessable_entity
    save(**valid_settings.merge(smtp_authentication: "xoauth"))
    assert_response :unprocessable_entity
    save(**valid_settings.merge(smtp_address: "smtp.lab.example; rm -rf /"))
    assert_response :unprocessable_entity
    assert_nil MailSetting.current
  end

  test "saved settings apply to every message at send time" do
    MailSetting.create!(valid_settings.except(:smtp_port).merge(smtp_port: 2525))
    resolved = OutgoingMail.current
    assert_equal "database", resolved.source
    assert_equal "Lab <no-reply@lab.example>", resolved.from
    assert_equal({ address: "smtp.lab.example", port: 2525, enable_starttls_auto: true, domain: "lab.example",
      user_name: "mailer", password: SMTP_SECRET, authentication: :login }, resolved.smtp)

    message = Mail.new
    original = ActionMailer::Base.delivery_method
    ActionMailer::Base.delivery_method = :smtp # outside the test adapter, the message is redirected
    OutgoingMail.apply!(message, resolved)
    assert_kind_of Mail::SMTP, message.delivery_method
    assert_equal "smtp.lab.example", message.delivery_method.settings[:address]
    assert message.raise_delivery_errors
  ensure
    ActionMailer::Base.delivery_method = original if original
  end

  test "mail is sent from the saved sender" do
    MailSetting.create!(valid_settings)
    invitation = Invitation.new(project: Project.new(name: "Lab"), invited_by: @admin,
      email_address: "b@example.test", role: "viewer", expires_at: 1.day.from_now)
    mail = InvitationsMailer.invite(invitation, "http://localhost:5173/invite#x")
    assert_equal [ "no-reply@lab.example" ], mail.from
  end

  test "an undecryptable password is reported so the admin re-enters it" do
    setting = MailSetting.create!(valid_settings)
    MailSetting.connection.execute("UPDATE mail_settings SET smtp_password = '{\"p\":\"garbage\",\"h\":{}}'")
    setting.reload
    assert setting.password_set?
    assert_not setting.password_readable?
  end

  test "removing the settings falls back to credentials" do
    sign_in(@admin)
    save(**valid_settings)
    delete api_admin_mail_settings_path, headers: csrf
    assert_response :success
    assert_nil MailSetting.current
    assert_includes %w[credentials none], body["source"]
  end

  test "a test email is sent with the saved settings and reported" do
    sign_in(@admin)
    save(**valid_settings)
    post test_api_admin_mail_settings_path, params: { to: "me@example.test" }, headers: csrf, as: :json
    assert_response :success
    assert_equal "sent", body["status"]
    assert_equal "database", body["source"]
    assert_equal [ "me@example.test" ], ActionMailer::Base.deliveries.last.to

    post test_api_admin_mail_settings_path, params: { to: "not-an-email" }, headers: csrf, as: :json
    assert_response :unprocessable_entity
  end

  test "a failed test email reports the reason without the password" do
    sign_in(@admin)
    save(**valid_settings)
    original = AdminMailer.method(:test_email)
    AdminMailer.singleton_class.send(:define_method, :test_email) { |*| raise IOError, "535 bad credentials #{SMTP_SECRET}" }
    post test_api_admin_mail_settings_path, params: { to: "me@example.test" }, headers: csrf, as: :json
    assert_equal "failed", body["status"]
    assert_match(/535 bad credentials \[FILTERED\]/, body["error"])
    assert_not_includes response.body, SMTP_SECRET
  ensure
    AdminMailer.singleton_class.send(:define_method, :test_email, original) if original
  end

  test "non-admins and personal tokens cannot see or change mail settings" do
    sign_in(@operator)
    get api_admin_mail_settings_path
    assert_response :not_found
    save(**valid_settings)
    assert_response :not_found
    assert_nil MailSetting.current
  end
end
