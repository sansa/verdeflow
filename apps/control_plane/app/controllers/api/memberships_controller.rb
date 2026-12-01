# Project membership management for project maintainers and system admins, from
# a browser session only. A project always keeps at least one
# project_maintainer: removing or demoting the last one is refused, under a lock
# on the project so concurrent changes cannot both pass the check.
class Api::MembershipsController < Api::BaseController
  MAINTAINER = "project_maintainer".freeze

  before_action :require_browser_session!

  def index
    return unless authorize_member_management!

    memberships = current_project.memberships.includes(:user).order(:id)
    render json: { memberships: memberships.map { |membership| membership_json(membership) },
      roles: Membership::ROLES }
  end

  def create
    return unless authorize_member_management!

    user = User.find_by(email_address: params.require(:email_address).to_s.strip.downcase)
    return render json: { error: "user_not_found" }, status: :not_found if user.nil?
    if current_project.memberships.exists?(user: user)
      return render json: { error: "already_member" }, status: :unprocessable_entity
    end

    membership = current_project.memberships.create!(user: user, role: params.require(:role))
    audit("membership:create", membership)
    render json: { membership: membership_json(membership) }, status: :created
  end

  def update
    return unless authorize_member_management!

    role = params.require(:role)
    membership = current_project.with_lock do
      found = current_project.memberships.find(params[:id])
      next :last_maintainer if removes_last_maintainer?(found) && role != MAINTAINER

      found.update!(role: role)
      audit("membership:update", found)
      found
    end
    return refuse_last_maintainer if membership == :last_maintainer

    render json: { membership: membership_json(membership) }
  end

  def destroy
    return unless authorize_member_management!

    outcome = current_project.with_lock do
      membership = current_project.memberships.find(params[:id])
      next :last_maintainer if removes_last_maintainer?(membership)

      membership.destroy!
      audit("membership:destroy", membership)
      :destroyed
    end
    return refuse_last_maintainer if outcome == :last_maintainer

    head :no_content
  end

  private
    def removes_last_maintainer?(membership)
      membership.role == MAINTAINER && current_project.memberships.where(role: MAINTAINER).count == 1
    end

    def refuse_last_maintainer
      render json: { error: "last_maintainer" }, status: :unprocessable_entity
    end

    def audit(action, membership)
      AuditEvent.record!(actor: Current.user, project: current_project, action: action,
        outcome: "allowed", resource: membership, ip_address: request.remote_ip)
    end

    def membership_json(membership)
      { id: membership.id, user_id: membership.user_id, email_address: membership.user.email_address,
        role: membership.role, lab_operator_approved: membership.user.lab_operator?,
        you: membership.user_id == Current.user.id, created_at: membership.created_at }
    end
end
