class Api::PersonalAccessTokensController < Api::BaseController
  before_action :require_browser_session!

  def index
    return unless authorize_project!("experiments:read")

    tokens = Current.user.personal_access_tokens.where(project: current_project).order(:id)
    render json: { tokens: tokens.map { |token| metadata(token) } }
  end

  def create
    return unless authorize_project!("experiments:read")

    token, secret = PersonalAccessToken.issue!(user: Current.user, project: current_project,
      name: params.require(:name), scopes: params.require(:scopes), expires_at: Time.iso8601(params.require(:expires_at)))
    AuditEvent.record!(actor: Current.user, project: current_project, action: "token:create", outcome: "allowed", resource: token, ip_address: request.remote_ip)
    render json: { token: metadata(token), secret: secret }, status: :created
  rescue ArgumentError
    render json: { error: "invalid_expiry" }, status: :unprocessable_entity
  end

  def destroy
    return unless authorize_project!("experiments:read")

    token = Current.user.personal_access_tokens.where(project: current_project).find_by!(public_id: params[:token_id])
    token.revoke!
    AuditEvent.record!(actor: Current.user, project: current_project, action: "token:revoke", outcome: "allowed", resource: token, ip_address: request.remote_ip)
    head :no_content
  end

  private
    def metadata(token)
      token.slice(:name, :scopes, :expires_at, :revoked_at, :last_used_at).merge(id: token.public_id)
    end
end
