class Api::RunsController < Api::BaseController
  def index
    return unless authorize_project!("experiments:read")

    manifest = project_manifests.find(nested_manifest_id)
    runs, pagination = paginate(manifest.runs.order(:id))
    render json: { runs: runs.map { |run| run_json(run) }, pagination: pagination }
  end

  def show
    return unless authorize_project!("experiments:read")

    run = project_runs.find_by!(public_id: params[:run_id])
    render json: { run: run_json(run, detailed: true) }
  end

  LEASE_TTL = 1.hour

  # Starts a research repetition of an accepted manifest and its first attempt,
  # returning stable run and attempt identifiers. When the manifest declares
  # measurement instruments, their channels are reserved atomically and a lease
  # is acquired before the run exists; an uncommissioned or already-held channel
  # fails the start and creates no run. Idempotent when a repetition_index is
  # supplied: the same index returns the existing run without re-reserving.
  def create
    return unless authorize_project!("experiments:write")

    manifest = project_manifests.find(nested_manifest_id)
    unless manifest.state == "accepted"
      return render json: { error: "manifest_not_accepted" }, status: :unprocessable_entity
    end

    requested_index = params[:repetition_index].presence&.to_i
    created = false
    run = attempt = nil
    begin
      manifest.with_lock do
        existing = manifest.runs.find_by(repetition_index: requested_index) if requested_index
        if existing
          run = existing
          attempt = existing.attempts.order(:sequence).last
        else
          created = true
          index = requested_index || manifest.runs.maximum(:repetition_index).to_i + 1
          run = manifest.start_repetition!(index: index)
          attempt = run.start_attempt!
          reserve_resources!(manifest, run)
        end
      end
    rescue Resources::Reservation::ResourceUnavailable => error
      return render json: { error: "resource_unavailable", resource: error.resource_ref, detail: error.message },
        status: :unprocessable_entity
    rescue Resources::Reservation::Conflict => error
      return render json: { error: "resource_conflict", resource: error.resource_ref, detail: error.message },
        status: :conflict
    end

    if created
      AuditEvent.record!(actor: Current.user, project: current_project, action: "run:create",
        outcome: "allowed", resource: run, ip_address: request.remote_ip)
    end
    render json: { run: run_json(run, detailed: true), attempt: attempt_json(attempt) },
      status: created ? :created : :ok
  end

  def update
    return unless authorize_project!("experiments:write")

    run = project_runs.find_by!(public_id: params[:run_id])
    return render json: { error: "invalid_state" }, status: :unprocessable_entity unless params[:state] == "cancelled"

    run.transition_to!(:cancelled)
    release_reservation!(run)
    AuditEvent.record!(actor: Current.user, project: current_project, action: "run:cancel",
      outcome: "allowed", resource: run, ip_address: request.remote_ip)
    render json: { run: run_json(run) }
  end

  private
    # Reserves the manifest's declared instrument channels for this run and leases
    # them. Resources::Reservation refuses uncommissioned or already-held
    # channels, which rolls back the enclosing transaction (and the new run).
    def reserve_resources!(manifest, run)
      refs = manifest_instrument_refs(manifest)
      return if refs.empty?

      reservation = Resources::Reservation.reserve!(resource_refs: refs, held_by: held_by(run), project: current_project)
      reservation.acquire_lease!(ttl: LEASE_TTL)
    end

    def release_reservation!(run)
      Resources::Reservation.where(held_by: held_by(run), state: "active").find_each(&:release!)
    end

    def manifest_instrument_refs(manifest)
      content = manifest.content || {}
      Array(content.dig("measurement", "instruments")).filter_map { |instrument| instrument["resource_id"] }.uniq
    end

    def held_by(run)
      "run:#{run.public_id}"
    end

    # Nested under resources :manifests (param: :manifest_id), so Rails exposes the
    # parent id as params[:manifest_manifest_id] in these run routes.
    def nested_manifest_id
      params[:manifest_manifest_id]
    end

    def project_manifests
      Experiments::Manifest.joins(:plan).where(experiments_plans: { project_id: current_project.id })
    end

    def project_runs
      Experiments::Run.joins(manifest: :plan).where(experiments_plans: { project_id: current_project.id })
    end

    def run_json(run, detailed: false)
      json = { public_id: run.public_id, manifest_id: run.manifest_id, repetition_index: run.repetition_index,
        state: run.state, created_at: run.created_at, updated_at: run.updated_at }
      json[:attempts] = run.attempts.order(:sequence).map { |attempt| attempt_json(attempt) } if detailed
      json
    end

    def attempt_json(attempt)
      return nil if attempt.nil?

      { public_id: attempt.public_id, sequence: attempt.sequence, state: attempt.state,
        started_at: attempt.started_at, finished_at: attempt.finished_at }
    end
end
