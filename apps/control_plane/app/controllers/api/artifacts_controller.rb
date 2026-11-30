class Api::ArtifactsController < Api::BaseController
  def show
    return unless authorize_project!("artifacts:read")

    artifact = Experiments::Artifact.joins(run: { manifest: :plan })
      .where(experiments_plans: { project_id: current_project.id })
      .find_by!(public_id: params[:artifact_id])
    render json: { artifact: artifact.slice(:public_id, :kind, :created_at) }
  end
end
