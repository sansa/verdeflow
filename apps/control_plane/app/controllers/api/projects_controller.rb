class Api::ProjectsController < Api::BaseController
  def index
    projects = Current.personal_access_token ? Project.where(id: Current.personal_access_token.project_id) : Project.visible_to(Current.user)
    projects = projects.order(:id).to_a
    roles = Membership.where(user: Current.user, project_id: projects.map(&:id)).pluck(:project_id, :role).to_h
    render json: { projects: projects.map { |project| project_json(project, role: roles[project.id]) } }
  end

  def show
    return unless authorize_project!("experiments:read")

    policy = Access::Policy.new(Current.user, current_project)
    render json: { project: project_json(current_project, role: policy.role,
      can_manage_members: Current.personal_access_token.nil? && policy.manage_members?) }
  end

  # Creates a project from a browser session; the creator becomes its
  # project_maintainer. Personal tokens are project-bound and cannot create one.
  def create
    return unless require_browser_session!

    project = Project.transaction do
      Project.create!(name: params.require(:name).to_s.strip).tap do |created|
        created.memberships.create!(user: Current.user, role: "project_maintainer")
      end
    end
    AuditEvent.record!(actor: Current.user, project: project, action: "project:create",
      outcome: "allowed", resource: project, ip_address: request.remote_ip)
    render json: { project: project_json(project, role: "project_maintainer", can_manage_members: true) }, status: :created
  end

  private
    def project_json(project, role: nil, can_manage_members: nil)
      json = { id: project.public_id, name: project.name, role: role }
      json[:can_manage_members] = can_manage_members unless can_manage_members.nil?
      json
    end
end
