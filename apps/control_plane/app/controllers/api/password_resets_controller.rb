# Forgot-password flow. Requesting a reset always answers 202 (no account
# enumeration) and emails a link to the UI's reset page with the token in the
# #fragment. Completing it takes the token in the JSON body, never the URL path,
# so it stays out of request logs. A completed reset ends every session and
# revokes every personal token of the account.
class Api::PasswordResetsController < Api::BaseController
  skip_before_action :authenticate_request
  rate_limit to: 10, within: 3.minutes, with: -> { render json: { error: "rate_limited" }, status: :too_many_requests }

  def create
    user = User.find_by(email_address: params.require(:email_address).to_s.strip.downcase)
    PasswordsMailer.reset(user).deliver_later if user && !user.disabled?
    head :accepted
  end

  # POST /api/password_reset/complete {token, password, password_confirmation}
  def complete
    user = User.find_by_password_reset_token!(params.require(:token))
    raise ActiveSupport::MessageVerifier::InvalidSignature if user.disabled?

    user.update!(password: params.require(:password), password_confirmation: params.require(:password_confirmation))
    user.sessions.destroy_all
    user.personal_access_tokens.where(revoked_at: nil).update_all(revoked_at: Time.current)
    AuditEvent.record!(actor: user, project: nil, action: "password:reset", outcome: "allowed", ip_address: request.remote_ip)
    head :no_content
  rescue ActiveSupport::MessageVerifier::InvalidSignature, ActiveRecord::RecordNotFound
    render json: { error: "invalid_reset_token" }, status: :unprocessable_entity
  end
end
