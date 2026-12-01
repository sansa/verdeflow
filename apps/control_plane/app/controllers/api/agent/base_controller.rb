# Base for the agent-facing surface. Participants authenticate with their
# opaque attempt grant (Bearer), not a human session or personal token, so this
# does not inherit the human authentication in Api::BaseController.
class Api::Agent::BaseController < ActionController::API
  rescue_from ActiveRecord::RecordNotFound do
    render json: { error: "not_found" }, status: :not_found
  end

  rescue_from ActionController::ParameterMissing do
    render json: { error: "missing_parameter" }, status: :bad_request
  end

  rescue_from Resources::AttemptGrant::Unknown do
    render json: { error: "invalid_grant" }, status: :unauthorized
  end

  rescue_from Resources::AttemptGrant::Revoked do
    render json: { error: "grant_revoked" }, status: :forbidden
  end

  rescue_from Resources::AttemptGrant::Expired do
    render json: { error: "grant_expired" }, status: :forbidden
  end

  rescue_from Resources::AttemptGrant::WrongMachine do
    render json: { error: "machine_mismatch" }, status: :forbidden
  end

  rescue_from Resources::AttemptGrant::NotPermitted do
    render json: { error: "operation_not_permitted" }, status: :forbidden
  end

  rescue_from Resources::AttemptGrant::Fenced do
    render json: { error: "lease_fenced" }, status: :conflict
  end

  private
    def grant_secret
      authorization = request.authorization.to_s
      authorization.delete_prefix("Bearer ") if authorization.start_with?("Bearer ")
    end

    def require_grant_bearer!
      return true if grant_secret.present?

      render json: { error: "unauthorized" }, status: :unauthorized
      false
    end
end
