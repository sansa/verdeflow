class ApplicationMailer < ActionMailer::Base
  default from: -> { OutgoingMail.current.from }
  layout "mailer"

  # Settings saved in the admin UI apply to every message at send time.
  after_action { OutgoingMail.apply!(message) }
end
