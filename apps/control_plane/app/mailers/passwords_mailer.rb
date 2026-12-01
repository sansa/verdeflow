class PasswordsMailer < ApplicationMailer
  # Not queued with the link: the mail job is enqueued with the user only, and
  # the token is generated when the job renders the message.
  def reset(user)
    @user = user
    @url = "#{Rails.configuration.x.ui_url.to_s.chomp('/')}/reset-password##{user.password_reset_token}"
    mail subject: "Reset your VerdeFlow password", to: user.email_address
  end
end
