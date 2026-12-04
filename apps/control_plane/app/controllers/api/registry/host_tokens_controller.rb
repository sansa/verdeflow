# Device-agent tokens for a commissioned host (vf-agent --daemon). A token is
# valid until revoked; its secret is returned once, at creation. Lab operators
# and system admins only, from a browser session.
class Api::Registry::HostTokensController < Api::Registry::BaseController
  def self.token_json(token)
    { id: token.public_id, name: token.name, created_at: token.created_at, last_used_at: token.last_used_at,
      revoked_at: token.revoked_at }
  end

  def create
    return unless authorize_lab_management!

    token, secret = Resources::HostToken.issue!(host: host, name: params[:name].presence || "device agent",
      created_by: Current.user)
    AuditEvent.record!(actor: Current.user, project: nil, action: "device_token:create", outcome: "allowed",
      resource: token, ip_address: request.remote_ip)
    render json: { token: self.class.token_json(token), secret: secret, machine_identity: host.resource_id },
      status: :created
  end

  def destroy
    return unless authorize_lab_management!

    token = host.tokens.find_by!(public_id: params[:id])
    token.revoke!
    # Roles queued for the agent and not yet claimed go nowhere now.
    host.agent_assignments.pending.update_all(state: "expired") unless host.device_agent?
    AuditEvent.record!(actor: Current.user, project: nil, action: "device_token:revoke", outcome: "allowed",
      resource: token, ip_address: request.remote_ip)
    head :no_content
  end

  private
    def host
      @host ||= Resources::Host.find_by!(resource_id: "reg:host/#{params[:host_slug]}")
    end
end
