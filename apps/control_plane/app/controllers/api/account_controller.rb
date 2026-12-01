# The signed-in user's own account, from a browser session: change the password
# (the current one is required; other sessions are ended) and list or end the
# account's active browser sessions.
class Api::AccountController < Api::BaseController
  before_action :require_browser_session!
  rate_limit to: 10, within: 3.minutes, only: :update_password,
    with: -> { render json: { error: "rate_limited" }, status: :too_many_requests }

  # GET /api/account/sessions
  def sessions
    active = Current.user.sessions.where(created_at: 12.hours.ago..).order(created_at: :desc)
    render json: { sessions: active.map { |session| session_json(session) } }
  end

  # DELETE /api/account/sessions/:id (ending the current one signs you out)
  def end_session
    session = Current.user.sessions.find(params[:id])
    current = session.id == Current.session.id
    session.destroy!
    cookies.delete(:session_id) if current
    AuditEvent.record!(actor: Current.user, project: nil, action: "session:revoke", outcome: "allowed",
      ip_address: request.remote_ip)
    head :no_content
  end

  # PATCH /api/account/password {current_password, password, password_confirmation}
  def update_password
    unless Current.user.authenticate(params.require(:current_password))
      AuditEvent.record!(actor: Current.user, project: nil, action: "password:change", outcome: "denied",
        ip_address: request.remote_ip)
      return render json: { error: "invalid_current_password" }, status: :unprocessable_entity
    end

    Current.user.update!(password: params.require(:password), password_confirmation: params.require(:password_confirmation))
    Current.user.sessions.where.not(id: Current.session.id).destroy_all
    AuditEvent.record!(actor: Current.user, project: nil, action: "password:change", outcome: "allowed",
      ip_address: request.remote_ip)
    head :no_content
  end

  private
    def session_json(session)
      { id: session.id, created_at: session.created_at, user_agent: session.user_agent,
        ip_address: session.ip_address, current: session.id == Current.session.id }
    end
end
