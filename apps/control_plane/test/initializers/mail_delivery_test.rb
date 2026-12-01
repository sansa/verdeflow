require "test_helper"

class MailDeliveryTest < ActiveSupport::TestCase
  test "no SMTP address means no SMTP settings" do
    assert_nil VerdeflowMailSettings.smtp(nil)
    assert_nil VerdeflowMailSettings.smtp({ address: "  " })
  end

  test "an address alone gives STARTTLS on port 587 without credentials" do
    assert_equal({ address: "smtp.lab.example", port: 587, enable_starttls_auto: true },
      VerdeflowMailSettings.smtp({ address: "smtp.lab.example" }))
  end

  test "credentials, port, domain, and authentication are read from the credentials hash" do
    settings = VerdeflowMailSettings.smtp({ address: "smtp.lab.example", port: 2525, user_name: "mailer",
      password: "s3cret", authentication: "login", domain: "lab.example" })
    assert_equal 2525, settings[:port]
    assert_equal [ "mailer", "s3cret", :login, "lab.example" ], settings.values_at(:user_name, :password, :authentication, :domain)
  end

  test "a non-numeric port or unknown authentication is rejected" do
    assert_raises(ArgumentError) { VerdeflowMailSettings.smtp({ address: "x", port: "abc" }) }
    assert_raises(ArgumentError) { VerdeflowMailSettings.smtp({ address: "x", user_name: "u", authentication: "xoauth" }) }
  end

  test "the sender defaults and can be set" do
    assert_equal VerdeflowMailSettings::DEFAULT_FROM, VerdeflowMailSettings.from(nil)
    assert_equal "Lab <no-reply@lab.example>", VerdeflowMailSettings.from(" Lab <no-reply@lab.example> ")
  end
end
