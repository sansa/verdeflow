class Api::MembershipsController < Api::BaseController
  before_action :require_browser_session!

  def index
    return unless authorize_member_management!

    render json: { memberships: current_project.memberships.includes(:user).order(:id).map { |membership|
      { id: membership.id, user_id: membership.user_id, email_address: membership.user.email_address, role: membership.role }
    } }
  end

  def create
    return unless authorize_member_management!

    user = User.find_by!(email_address: params.require(:email_address).to_s.strip.downcase)
    membership = current_project.memberships.create!(user: user, role: params.require(:role))
    AuditEvent.record!(actor: Current.user, project: current_project, action: "membership:create", outcome: "allowed", resource: membership, ip_address: request.remote_ip)
    render json: { id: membership.id, user_id: user.id, role: membership.role }, status: :created
  end

  def update
    return unless authorize_member_management!

    membership = current_project.memberships.find(params[:id])
    membership.update!(role: params.require(:role))
    AuditEvent.record!(actor: Current.user, project: current_project, action: "membership:update", outcome: "allowed", resource: membership, ip_address: request.remote_ip)
    render json: { id: membership.id, user_id: membership.user_id, role: membership.role }
  end

  def destroy
    return unless authorize_member_management!

    membership = current_project.memberships.find(params[:id])
    membership.destroy!
    AuditEvent.record!(actor: Current.user, project: current_project, action: "membership:destroy", outcome: "allowed", resource: membership, ip_address: request.remote_ip)
    head :no_content
  end
end
