class InvitationsMailer < ApplicationMailer
  def invite(invitation, url)
    @invitation = invitation
    @url = url
    mail subject: "You're invited to #{invitation.project.name} on VerdeFlow", to: invitation.email_address
  end
end
