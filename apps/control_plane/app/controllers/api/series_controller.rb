# A series runs a manifest's repetitions (and idle baselines) in order (#26).
#   GET  /projects/:pid/manifests/:mid/series   the manifest's series, newest first
#   POST /projects/:pid/manifests/:mid/series   start one (repetitions from the manifest unless given)
#   POST /projects/:pid/series/:id/cancel       stop after the current run
class Api::SeriesController < Api::BaseController
  def index
    return unless authorize_project!("experiments:read")

    manifest = project_manifests.find(params[:manifest_manifest_id])
    render json: { series: manifest_series(manifest).map { |s| series_json(s) } }
  end

  def create
    return unless authorize_project!("experiments:write")

    manifest = project_manifests.find(params[:manifest_manifest_id])
    return unless authorize_plan_owner!(manifest.plan)
    return render json: { error: "manifest_not_accepted" }, status: :unprocessable_entity unless manifest.state == "accepted"
    if Experiments::Series.where(manifest: manifest, state: Experiments::Series::ACTIVE).exists?
      return render json: { error: "series_active", detail: "a series of this manifest is already running" }, status: :conflict
    end
    resources = manifest.content&.dig("resources") || {}
    coordinated = %w[target collector_host load_generator].any? { |role| resources[role].present? }
    if coordinated && !AgentLauncher.available?
      return render json: { error: "agent_unavailable", detail: "vf-agent is not built on the control-plane host (VERDEFLOW_AGENT_BIN)" },
        status: :unprocessable_entity
    end

    series = Experiments::Series.for_manifest!(manifest, created_by_id: Current.user&.id,
      repetitions: params[:repetitions].presence&.to_i)
    SeriesExecutionJob.perform_later(series.public_id)
    AuditEvent.record!(actor: Current.user, project: current_project, action: "series:create",
      outcome: "allowed", resource: series, ip_address: request.remote_ip)
    render json: { series: series_json(series) }, status: :created
  rescue ActiveRecord::RecordInvalid => error
    render json: { error: "invalid_series", detail: error.record.errors.full_messages.to_sentence }, status: :unprocessable_entity
  end

  def cancel
    return unless authorize_project!("experiments:write")

    series = Experiments::Series.joins(manifest: :plan).where(experiments_plans: { project_id: current_project.id })
      .find_by!(public_id: params[:series_id])
    return unless authorize_plan_owner!(series.manifest.plan)

    if series.active?
      series.update!(cancel_requested: true)
      series.update!(state: "cancelled", finished_at: Time.current) if series.state == "pending" && series.position.zero?
      AuditEvent.record!(actor: Current.user, project: current_project, action: "series:cancel",
        outcome: "allowed", resource: series, ip_address: request.remote_ip)
    end
    render json: { series: series_json(series.reload) }
  end

  private
    def project_manifests
      Experiments::Manifest.joins(:plan).where(experiments_plans: { project_id: current_project.id })
    end

    def manifest_series(manifest)
      Experiments::Series.where(manifest: manifest).order(id: :desc).limit(20).includes(:runs)
    end

    def series_json(series)
      { id: series.public_id, state: series.state, repetitions: series.repetitions, baseline: series.baseline,
        total: series.total, position: series.position, cancel_requested: series.cancel_requested, error: series.error,
        plan: series.plan, started_at: series.started_at, finished_at: series.finished_at, created_at: series.created_at,
        runs: series.runs.map { |r| { public_id: r.public_id, position: r.series_position, condition: r.condition,
                                      request_index: r.request_index, state: r.state } } }
    end
end
