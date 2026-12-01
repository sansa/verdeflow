# Installation administration of accounts, for system admins from a browser
# session: list accounts, approve or withdraw lab-operator status, grant or
# remove system-admin, and disable or re-enable an account. Every change is
# audited. Safeguards: an admin cannot remove their own admin rights or disable
# themselves, the installation always keeps an active system admin, and
# lab-operator approval cannot be withdrawn while the account still holds the
# lab_operator role in a project.
class Api::Admin::UsersController < Api::BaseController
  FLAGS = %w[lab_operator system_admin].freeze

  before_action :require_browser_session!
  before_action :require_system_admin!

  def index
    users = User.order(:id).includes(memberships: :project)
    render json: { users: users.map { |user| user_json(user) } }
  end

  def update
    outcome = User.transaction do
      # Serialize admin changes so two concurrent updates cannot both remove the
      # last active system admin.
      User.where(system_admin: true).lock.load
      user = User.find(params[:id])
      changes = requested_changes(user)
      refusal = refusal_for(user, changes)
      next refusal if refusal

      apply!(user, changes)
      AuditEvent.record!(actor: Current.user, project: nil, action: "user:update", outcome: "allowed",
        resource: user, ip_address: request.remote_ip)
      user
    end
    return render(json: outcome, status: :unprocessable_entity) if outcome.is_a?(Hash)

    render json: { user: user_json(outcome.reload) }
  end

  private
    def require_system_admin!
      return true if Current.user&.system_admin? && !Current.user.disabled?

      render json: { error: "not_found" }, status: :not_found
      false
    end

    def requested_changes(user)
      changes = {}
      FLAGS.each do |flag|
        next unless params.key?(flag)

        value = ActiveModel::Type::Boolean.new.cast(params[flag])
        changes[flag] = value unless value == user.public_send(flag)
      end
      if params.key?(:disabled)
        disabled = ActiveModel::Type::Boolean.new.cast(params[:disabled])
        changes["disabled"] = disabled unless disabled == user.disabled?
      end
      changes
    end

    def refusal_for(user, changes)
      self_change = user.id == Current.user.id
      if self_change && (changes["system_admin"] == false || changes["disabled"] == true)
        return { error: "cannot_change_self" }
      end

      loses_admin = user.system_admin? && !user.disabled? &&
        (changes["system_admin"] == false || changes["disabled"] == true)
      if loses_admin && User.enabled.where(system_admin: true).where.not(id: user.id).none?
        return { error: "last_system_admin" }
      end

      if changes["lab_operator"] == false
        projects = user.memberships.where(role: "lab_operator").includes(:project).map { |m| m.project.name }
        return { error: "lab_operator_memberships", projects: projects } if projects.any?
      end
      nil
    end

    def apply!(user, changes)
      flags = changes.slice(*FLAGS)
      user.update!(flags) if flags.any?
      case changes["disabled"]
      when true then user.disable!
      when false then user.enable!
      end
    end

    def user_json(user)
      { id: user.id, email_address: user.email_address, lab_operator: user.lab_operator?,
        system_admin: user.system_admin?, disabled: user.disabled?, disabled_at: user.disabled_at,
        you: user.id == Current.user.id, created_at: user.created_at,
        memberships: user.memberships.map { |m| { project_id: m.project.public_id, project_name: m.project.name, role: m.role } } }
    end
end
