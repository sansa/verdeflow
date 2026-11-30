class Api::RunsController < Api::BaseController
  def show
    return unless authorize_project!("experiments:read")

    run = project_runs.find_by!(public_id: params[:run_id])
    render json: { run: run.slice(:public_id, :repetition_index, :state, :created_at, :updated_at) }
  end

  def update
    return unless authorize_project!("experiments:write")

    run = project_runs.find_by!(public_id: params[:run_id])
    return render json: { error: "invalid_state" }, status: :unprocessable_entity unless params[:state] == "cancelled"

    run.transition_to!(:cancelled)
    AuditEvent.record!(actor: Current.user, project: current_project, action: "run:cancel", outcome: "allowed", resource: run, ip_address: request.remote_ip)
    render json: { run: run.slice(:public_id, :state) }
  end

  private
    def project_runs
      Experiments::Run.joins(manifest: :plan).where(experiments_plans: { project_id: current_project.id })
    end
end
