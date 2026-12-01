class Api::ArtifactsController < Api::BaseController
  def index
    return unless authorize_project!("artifacts:read")

    run = project_runs.find_by!(public_id: params[:run_run_id])
    artifacts, pagination = paginate(run.artifacts.order(:id))
    render json: { artifacts: artifacts.map { |artifact| artifact_json(artifact) }, pagination: pagination }
  end

  def show
    return unless authorize_project!("artifacts:read")

    artifact = project_artifacts.find_by!(public_id: params[:artifact_id])
    render json: { artifact: artifact_json(artifact, detailed: true) }
  end

  # Declares an upload: binds the artifact to its run, attempt, expected size,
  # and checksum, and returns the storage key to upload to. The artifact starts
  # pending and is not evidence until sealed.
  def create
    return unless authorize_project!("experiments:write")

    run = project_runs.find_by!(public_id: params[:run_run_id])
    return unless authorize_plan_owner!(run.manifest.plan)
    attempt = run.attempts.find_by!(public_id: params[:attempt_id]) if params[:attempt_id].present?
    artifact = run.artifacts.create!(
      kind: params.require(:kind),
      attempt: attempt,
      expected_bytes: params.require(:expected_bytes),
      expected_sha256: params.require(:expected_sha256),
      measurement_boundary: params[:measurement_boundary],
      storage_key: "artifacts/#{SecureRandom.uuid}"
    )
    AuditEvent.record!(actor: Current.user, project: current_project, action: "artifact:declare",
      outcome: "allowed", resource: artifact, ip_address: request.remote_ip)
    render json: { artifact: artifact_json(artifact, detailed: true) }, status: :created
  end

  # Finalizes an upload by verifying delivered bytes against the declared size
  # and checksum. A mismatch records the artifact as rejected and returns 422.
  def seal
    return unless authorize_project!("experiments:write")

    artifact = project_artifacts.find_by!(public_id: params[:artifact_id])
    return unless authorize_plan_owner!(artifact.run.manifest.plan)
    artifact.seal!(byte_size: params.require(:byte_size), sha256: params.require(:sha256))
    AuditEvent.record!(actor: Current.user, project: current_project, action: "artifact:seal",
      outcome: artifact.sealed? ? "allowed" : "denied", resource: artifact, ip_address: request.remote_ip)

    if artifact.sealed?
      render json: { artifact: artifact_json(artifact, detailed: true) }
    else
      render json: { error: "artifact_rejected", reason: artifact.rejected_reason,
        artifact: artifact_json(artifact, detailed: true) }, status: :unprocessable_entity
    end
  end

  private
    def project_runs
      Experiments::Run.joins(manifest: :plan).where(experiments_plans: { project_id: current_project.id })
    end

    def project_artifacts
      Experiments::Artifact.joins(run: { manifest: :plan }).where(experiments_plans: { project_id: current_project.id })
    end

    def artifact_json(artifact, detailed: false)
      json = { public_id: artifact.public_id, kind: artifact.kind, state: artifact.state, created_at: artifact.created_at }
      if detailed
        json.merge!(
          attempt_id: artifact.attempt&.public_id,
          measurement_boundary: artifact.measurement_boundary,
          expected_bytes: artifact.expected_bytes, expected_sha256: artifact.expected_sha256,
          byte_size: artifact.byte_size, sha256: artifact.sha256,
          storage_key: artifact.storage_key, sealed_at: artifact.sealed_at,
          rejected_reason: artifact.rejected_reason
        )
      end
      json
    end
end
