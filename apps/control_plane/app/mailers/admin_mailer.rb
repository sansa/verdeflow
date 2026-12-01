class AdminMailer < ApplicationMailer
  def test_email(to)
    @to = to
    mail subject: "VerdeFlow test email", to: to
  end
end
