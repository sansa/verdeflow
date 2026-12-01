# The instrument registry is lab-global (not project-scoped): any authenticated
# user may read the catalog of commissioned devices, but commissioning changes
# are restricted to lab operators / system admins acting from a browser session
# (never a project-scoped token).
class Api::Registry::BaseController < Api::BaseController
  private
    def authorize_lab_management!
      permitted = Current.personal_access_token.nil? && (Current.user.system_admin? || Current.user.lab_operator?)
      AuditEvent.record!(actor: Current.user, project: nil, action: "registry:manage",
        outcome: permitted ? "allowed" : "denied", ip_address: request.remote_ip)
      return true if permitted

      render json: { error: "lab_admin_required" }, status: :forbidden
      false
    end
end
