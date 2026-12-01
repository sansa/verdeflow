require "test_helper"

class MailDeliveryTest < ActiveSupport::TestCase
  test "no SMTP address means no SMTP settings" do
    assert_nil VerdeflowMailSettings.smtp({})
    assert_nil VerdeflowMailSettings.smtp({ "VERDEFLOW_SMTP_ADDRESS" => "  " })
  end

  test "an address alone gives STARTTLS on port 587 without credentials" do
    settings = VerdeflowMailSettings.smtp({ "VERDEFLOW_SMTP_ADDRESS" => "smtp.lab.example" })
    assert_equal({ address: "smtp.lab.example", port: 587, enable_starttls_auto: true }, settings)
  end

  test "credentials, port, domain, and authentication are read from the environment" do
    settings = VerdeflowMailSettings.smtp({
      "VERDEFLOW_SMTP_ADDRESS" => "smtp.lab.example", "VERDEFLOW_SMTP_PORT" => "2525",
      "VERDEFLOW_SMTP_USERNAME" => "mailer", "VERDEFLOW_SMTP_PASSWORD" => "s3cret",
      "VERDEFLOW_SMTP_AUTHENTICATION" => "login", "VERDEFLOW_SMTP_DOMAIN" => "lab.example"
    })
    assert_equal 2525, settings[:port]
    assert_equal [ "mailer", "s3cret", :login, "lab.example" ], settings.values_at(:user_name, :password, :authentication, :domain)
  end

  test "a non-numeric port is rejected" do
    assert_raises(ArgumentError) { VerdeflowMailSettings.smtp({ "VERDEFLOW_SMTP_ADDRESS" => "x", "VERDEFLOW_SMTP_PORT" => "abc" }) }
  end

  test "the sender defaults and can be set" do
    assert_equal VerdeflowMailSettings::DEFAULT_FROM, VerdeflowMailSettings.from({})
    assert_equal "Lab <no-reply@lab.example>", VerdeflowMailSettings.from({ "VERDEFLOW_MAIL_FROM" => "Lab <no-reply@lab.example>" })
  end

  test "mail is sent from the configured sender" do
    invitation = Invitation.new(project: Project.new(name: "Lab"), invited_by: User.new(email_address: "a@example.test"),
      email_address: "b@example.test", role: "viewer", expires_at: 1.day.from_now)
    mail = InvitationsMailer.invite(invitation, "http://localhost:5173/invite#x")
    assert_equal [ VerdeflowMailSettings.from(ENV)[/<(.+)>/, 1] || VerdeflowMailSettings.from(ENV) ], mail.from
  end
end
