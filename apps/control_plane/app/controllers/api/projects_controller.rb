class Api::ProjectsController < Api::BaseController
  def index
    projects = Current.personal_access_token ? Project.where(id: Current.personal_access_token.project_id) : Project.visible_to(Current.user)
    projects = projects.order(:id).to_a
    roles = Membership.where(user: Current.user, project_id: projects.map(&:id)).pluck(:project_id, :role).to_h
    activity = activity_for(projects.map(&:id))
    render json: { projects: projects.map { |project|
      project_json(project, role: roles[project.id]).merge(activity: activity[project.id])
    } }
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
    # Per project, for the projects list: plan, run, and member counts, how many
    # runs are in progress, and the latest run's state and time. A few grouped
    # queries, not one per project.
    def activity_for(project_ids)
      runs = Experiments::Run.joins(manifest: :plan).where(experiments_plans: { project_id: project_ids })
      run_counts = runs.group("experiments_plans.project_id").count
      active = runs.where(state: %w[pending active]).group("experiments_plans.project_id").count
      latest = runs.select("DISTINCT ON (experiments_plans.project_id) experiments_plans.project_id AS pid, " \
                           "experiments_runs.state, experiments_runs.updated_at")
        .reorder(Arel.sql("experiments_plans.project_id, experiments_runs.updated_at DESC, experiments_runs.id DESC"))
        .to_h { |run| [ run.pid, run ] }
      plans = Experiments::Plan.where(project_id: project_ids).group(:project_id).count
      members = Membership.where(project_id: project_ids).group(:project_id).count
      project_ids.index_with do |id|
        { plans: plans[id] || 0, runs: run_counts[id] || 0, active_runs: active[id] || 0, members: members[id] || 0,
          last_run_state: latest[id]&.state, last_run_at: latest[id]&.updated_at&.utc&.iso8601 }
      end
    end

    def project_json(project, role: nil, can_manage_members: nil)
      json = { id: project.public_id, name: project.name, role: role }
      json[:can_manage_members] = can_manage_members unless can_manage_members.nil?
      json
    end
end
