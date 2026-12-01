# Project invitations, managed by project maintainers and system admins from a
# browser session. Creating one returns the invite link once, so the maintainer
# can share it directly when email is not configured; it is also emailed when
# delivery works. The link carries the secret in its #fragment, which browsers
# never send to the server, so it stays out of request logs.
class Api::InvitationsController < Api::BaseController
  before_action :require_browser_session!

  def index
    return unless authorize_member_management!

    invitations = current_project.invitations.open.includes(:invited_by).order(:id)
    render json: { invitations: invitations.map { |invitation| invitation_json(invitation) } }
  end

  def create
    return unless authorize_member_management!

    email = params.require(:email_address).to_s.strip.downcase
    if User.exists?(email_address: email)
      return render json: { error: "account_exists" }, status: :unprocessable_entity
    end

    invitation, secret = Invitation.issue!(project: current_project, email_address: email,
      role: params.require(:role), invited_by: Current.user)
    url = self.class.invite_url(secret)
    email = deliver(invitation, url)
    AuditEvent.record!(actor: Current.user, project: current_project, action: "invitation:create",
      outcome: "allowed", resource: invitation, ip_address: request.remote_ip)
    render json: { invitation: invitation_json(invitation), invite_url: url, email: email }, status: :created
  end

  def destroy
    return unless authorize_member_management!

    invitation = current_project.invitations.find_by!(public_id: params[:id])
    invitation.revoke!
    AuditEvent.record!(actor: Current.user, project: current_project, action: "invitation:revoke",
      outcome: "allowed", resource: invitation, ip_address: request.remote_ip)
    head :no_content
  end

  def self.invite_url(secret)
    "#{Rails.configuration.x.ui_url.to_s.chomp('/')}/invite##{secret}"
  end

  private
    # Sent synchronously: a queued mail job would persist the secret link in the
    # job queue. Returns "sent", "failed", or "unconfirmed" (delivery disabled, or
    # errors suppressed so success cannot be known). A failure is reported, not
    # raised; the link still works.
    def deliver(invitation, url)
      mailer = ActionMailer::Base
      return "unconfirmed" unless mailer.perform_deliveries

      InvitationsMailer.invite(invitation, url).deliver_now
      mailer.raise_delivery_errors ? "sent" : "unconfirmed"
    rescue StandardError => error
      Rails.logger.warn("invitation email not sent: #{error.class}")
      "failed"
    end

    def invitation_json(invitation)
      { id: invitation.public_id, email_address: invitation.email_address, role: invitation.role,
        state: invitation.state, invited_by: invitation.invited_by.email_address,
        expires_at: invitation.expires_at, created_at: invitation.created_at }
    end
end
