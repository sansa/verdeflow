class Api::PlansController < Api::BaseController
  def index
    return unless authorize_project!("experiments:read")

    plans, pagination = paginate(project_plans.order(:id))
    creators = User.where(id: plans.map(&:created_by_id).compact).pluck(:id, :email_address).to_h
    render json: { plans: plans.map { |plan| plan_json(plan, creators: creators) }, pagination: pagination }
  end

  def show
    return unless authorize_project!("experiments:read")

    plan = project_plans.find_by!(public_id: params[:plan_id])
    render json: { plan: plan_json(plan, detailed: true) }
  end

  def create
    return unless authorize_project!("experiments:write")

    plan = Experiments::Plan.create!(project: current_project, title: params.require(:title), created_by_id: Current.user.id)
    AuditEvent.record!(actor: Current.user, project: current_project, action: "plan:create",
      outcome: "allowed", resource: plan, ip_address: request.remote_ip)
    render json: { plan: plan_json(plan, detailed: true) }, status: :created
  end

  private
    def project_plans
      Experiments::Plan.where(project_id: current_project.id)
    end

    def plan_json(plan, detailed: false, creators: nil)
      creator = creators ? creators[plan.created_by_id] : User.find_by(id: plan.created_by_id)&.email_address
      json = { id: plan.public_id, title: plan.title, created_at: plan.created_at,
        created_by: creator, can_write: plan_writable?(plan) }
      if detailed
        json[:manifests] = plan.manifests.order(:revision).map do |manifest|
          { id: manifest.id, revision: manifest.revision, state: manifest.state,
            schema_version: manifest.schema_version, content_sha256: manifest.content_sha256 }
        end
      end
      json
    end
end
