# A project's container-registry logins (#65). Any member can see that a login
# exists (name, registry, username); only project maintainers and system
# admins, from a browser session, add, replace, or remove one. The token is
# write-only: it is never returned.
class Api::RegistryCredentialsController < Api::BaseController
  def self.credential_json(credential)
    { id: credential.public_id, name: credential.name, registry: credential.registry, username: credential.username,
      token_readable: !credential.readable_token.nil?, last_used_at: credential.last_used_at, created_at: credential.created_at,
      images: credential.images.map(&:repository) }
  end

  def index
    return unless authorize_project!("experiments:read")

    credentials = Experiments::RegistryCredential.where(project: current_project).includes(:images).order(:name)
    render json: { credentials: credentials.map { |c| self.class.credential_json(c) },
                   can_manage: can_manage_credentials? }
  end

  def create
    return unless authorize_credentials!

    credential = Experiments::RegistryCredential.create!(project: current_project, created_by_id: Current.user.id,
      **params.permit(:name, :registry, :username, :token).to_h.symbolize_keys)
    audit("registry_credential:create", credential)
    render json: { credential: self.class.credential_json(credential) }, status: :created
  rescue ActiveRecord::RecordInvalid => e
    render json: { error: "invalid_credential", details: e.record.errors.full_messages }, status: :unprocessable_entity
  end

  # Replaces the token (or renames); the old token is not shown.
  def update
    return unless authorize_credentials!

    credential = find_credential
    credential.update!(params.permit(:name, :username, :token).to_h.compact_blank)
    audit("registry_credential:update", credential)
    render json: { credential: self.class.credential_json(credential) }
  rescue ActiveRecord::RecordInvalid => e
    render json: { error: "invalid_credential", details: e.record.errors.full_messages }, status: :unprocessable_entity
  end

  def destroy
    return unless authorize_credentials!

    credential = find_credential
    credential.destroy!
    audit("registry_credential:destroy", credential)
    head :no_content
  end

  private
    def find_credential
      Experiments::RegistryCredential.where(project: current_project).find_by!(public_id: params[:credential_id])
    end

    def can_manage_credentials?
      Current.personal_access_token.nil? && Access::Policy.new(Current.user, current_project).manage_experiments?
    end

    def authorize_credentials!
      return false unless authorize_project!("experiments:write")
      return true if can_manage_credentials?

      render json: { error: "maintainer_required" }, status: :forbidden
      false
    end

    def audit(action, credential)
      AuditEvent.record!(actor: Current.user, project: current_project, action: action, outcome: "allowed",
        resource: credential, ip_address: request.remote_ip)
    end
end
