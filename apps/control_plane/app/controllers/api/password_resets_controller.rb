class Api::PasswordResetsController < Api::BaseController
  skip_before_action :authenticate_request
  rate_limit to: 10, within: 3.minutes, only: :create, with: -> { render json: { error: "rate_limited" }, status: :too_many_requests }

  def create
    user = User.find_by(email_address: params.require(:email_address).to_s.strip.downcase)
    PasswordsMailer.reset(user).deliver_later if user && !user.disabled?
    head :accepted
  end

  def update
    user = User.find_by_password_reset_token!(params[:token])
    raise ActiveSupport::MessageVerifier::InvalidSignature if user.disabled?
    user.update!(params.permit(:password, :password_confirmation))
    user.sessions.destroy_all
    user.personal_access_tokens.where(revoked_at: nil).update_all(revoked_at: Time.current)
    AuditEvent.record!(actor: user, project: nil, action: "password:reset", outcome: "allowed", ip_address: request.remote_ip)
    head :no_content
  rescue ActiveSupport::MessageVerifier::InvalidSignature
    render json: { error: "invalid_reset_token" }, status: :unprocessable_entity
  end
end
