# The invitee's side of an invitation, before they have an account. The secret
# arrives in the JSON body (never the URL). Unknown, expired, revoked, and used
# invitations are indistinguishable (404 invitation_invalid). Accepting creates
# the account, joins the project, and signs the new user in.
class Api::InvitationAcceptancesController < Api::BaseController
  skip_before_action :authenticate_request
  rate_limit to: 20, within: 3.minutes, with: -> { render json: { error: "rate_limited" }, status: :too_many_requests }

  rescue_from Invitation::Invalid do
    render json: { error: "invitation_invalid" }, status: :not_found
  end

  rescue_from Invitation::AccountExists do
    render json: { error: "account_exists" }, status: :conflict
  end

  # POST /api/invitation/lookup {token}
  def show
    invitation = Invitation.find_usable!(params.require(:token))
    render json: { invitation: { email_address: invitation.email_address, role: invitation.role,
      project_name: invitation.project.name, invited_by: invitation.invited_by.email_address,
      expires_at: invitation.expires_at } }
  end

  # POST /api/invitation/accept {token, password, password_confirmation}
  def create
    invitation = Invitation.find_usable!(params.require(:token))
    user = invitation.accept!(password: params.require(:password),
      password_confirmation: params.require(:password_confirmation))
    start_new_session_for(user)
    AuditEvent.record!(actor: user, project: invitation.project, action: "invitation:accept",
      outcome: "allowed", resource: invitation, ip_address: request.remote_ip)
    render json: { user: { id: user.id, email_address: user.email_address },
      project: { id: invitation.project.public_id, name: invitation.project.name } }, status: :created
  end
end
