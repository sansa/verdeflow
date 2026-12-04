class Api::ResultsController < Api::BaseController
  def index
    return unless authorize_project!("experiments:read")

    run = project_runs.find_by!(public_id: params[:run_run_id])
    results, pagination = paginate(run.results.order(:id))
    render json: { results: results.map { |result| result_json(result) }, pagination: pagination }
  end

  def show
    return unless authorize_project!("experiments:read")

    result = project_results.find_by!(public_id: params[:result_id])
    render json: { result: result_json(result, document: true) }
  end

  # Ingests a computed energy result for an attempt of this run. Never overwrites
  # a prior analysis version: identical re-ingest is idempotent (200); a
  # conflicting document for an existing version is rejected (409).
  def create
    return unless authorize_project!("experiments:write")

    run = project_runs.find_by!(public_id: params[:run_run_id])
    return unless authorize_plan_owner!(run.manifest.plan)
    attempt = run.attempts.find_by!(public_id: params.require(:attempt_id))
    artifact = nil
    if params[:artifact_id].present?
      artifact = run.artifacts.find_by!(public_id: params[:artifact_id])
      return render json: { error: "artifact_not_sealed" }, status: :unprocessable_entity unless artifact.sealed?
    end
    document = params.require(:result).permit!.to_h

    result, created = Experiments::Result.ingest!(attempt: attempt, document: document, artifact: artifact)
    AuditEvent.record!(actor: Current.user, project: current_project, action: "result:ingest",
      outcome: "allowed", resource: result, ip_address: request.remote_ip) if created
    render json: { result: result_json(result, document: true) }, status: created ? :created : :ok
  rescue Experiments::Result::VersionConflict => error
    render json: { error: "result_version_exists", detail: error.message }, status: :conflict
  end

  private
    def project_runs
      Experiments::Run.joins(manifest: :plan).where(experiments_plans: { project_id: current_project.id })
    end

    def project_results
      Experiments::Result.joins(run: { manifest: :plan }).where(experiments_plans: { project_id: current_project.id })
    end

    def result_json(result, document: false)
      json = {
        public_id: result.public_id, run_id: result.run.public_id, attempt_id: result.attempt.public_id,
        artifact_id: result.artifact&.public_id, measurement_outcome: result.measurement_outcome,
        measurement_class: result.measurement_class, observable: result.observable, boundary: result.boundary,
        gross_energy_j: result.gross_energy_j, coverage: result.coverage, analysis_method: result.analysis_method,
        analysis_version: result.analysis_version, content_sha256: result.content_sha256, created_at: result.created_at,
        # Summary fields from the result document, for the run page's stat cards.
        mean_power_w: result.document&.dig("mean_power_w"),
        window_duration_s: result.document&.dig("window", "duration_s"),
        quality_flags: Array(result.document&.dig("quality_flags")),
        # The collector's own verdict: e.g. throttled, not_quiet (the run was disturbed).
        acquisition_flags: Array(result.document&.dig("acquisition", "flags"))
      }
      json[:document] = result.document if document
      json
    end
end
