class Api::SessionsController < Api::BaseController
  skip_before_action :authenticate_request, only: :create
  rate_limit to: 10, within: 3.minutes, only: :create, with: -> { render json: { error: "rate_limited" }, status: :too_many_requests }

  def create
    user = User.authenticate_by(params.permit(:email_address, :password))
    unless user
      AuditEvent.record!(actor: nil, project: nil, action: "session:create", outcome: "denied", ip_address: request.remote_ip)
      return render json: { error: "invalid_credentials" }, status: :unauthorized
    end

    start_new_session_for(user)
    AuditEvent.record!(actor: user, project: nil, action: "session:create", outcome: "allowed", ip_address: request.remote_ip)
    render json: { user: { id: user.id, email_address: user.email_address } }, status: :created
  end

  def destroy
    return unless require_browser_session!

    user = Current.user
    terminate_session
    AuditEvent.record!(actor: user, project: nil, action: "session:destroy", outcome: "allowed", ip_address: request.remote_ip)
    head :no_content
  end
end
