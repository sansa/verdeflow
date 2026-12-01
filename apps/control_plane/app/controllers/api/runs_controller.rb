class Api::RunsController < Api::BaseController
  def index
    return unless authorize_project!("experiments:read")

    manifest = project_manifests.find(nested_manifest_id)
    runs, pagination = paginate(manifest.runs.order(:id).includes(:attempts))
    latest = latest_results(runs.map(&:id))
    render json: { runs: runs.map { |run| run_summary_json(run, latest[run.id]) }, pagination: pagination }
  end

  def show
    return unless authorize_project!("experiments:read")

    run = project_runs.find_by!(public_id: params[:run_id])
    render json: { run: run_json(run, detailed: true) }
  end

  # Executes a software-estimator measurement for this run on the control-plane
  # host (one-click local path): enqueues the background job that runs the
  # measurement subprocess, seals the canonical samples, and ingests the result.
  # Only valid while the run is active with a pending attempt.
  def execute
    return unless authorize_project!("experiments:write")

    run = project_runs.find_by!(public_id: params[:run_id])
    return unless authorize_plan_owner!(run.manifest.plan)
    attempt = run.attempts.order(:sequence).last
    unless run.state == "active" && attempt&.state == "pending"
      return render json: { error: "run_not_executable" }, status: :unprocessable_entity
    end

    RunExecutionJob.perform_later(run.public_id)
    AuditEvent.record!(actor: Current.user, project: current_project, action: "run:execute",
      outcome: "allowed", resource: run, ip_address: request.remote_ip)
    render json: { run: run_json(run, detailed: true), status: "queued" }, status: :accepted
  end

  # The agent activity trail for this run: each authorized participant contact
  # (start / progress heartbeat / stop / complete / fail) recorded against the
  # run's attempts, so you can watch an agent report in. Reads from the audit log.
  def agent_events
    return unless authorize_project!("experiments:read")

    run = project_runs.find_by!(public_id: params[:run_id])
    attempts_by_id = run.attempts.index_by { |attempt| attempt.id.to_s }
    events = AuditEvent.where(resource_type: "Experiments::Attempt", resource_id: attempts_by_id.keys)
      .where("action LIKE 'agent:%'").order(:created_at)
    render json: { events: events.map { |event|
      { operation: event.action.delete_prefix("agent:"), outcome: event.outcome, at: event.created_at,
        attempt_sequence: attempts_by_id[event.resource_id]&.sequence }
    } }
  end

  # Cross-host coordination per attempt: participants, their acknowledgements and
  # clock relation (offset and uncertainty), the measured window, and the events.
  def coordination
    return unless authorize_project!("experiments:read")

    run = project_runs.find_by!(public_id: params[:run_id])
    render json: { attempts: run.attempts.order(:sequence).map { |attempt| Coordination.new(attempt).summary } }
  end

  LEASE_TTL = 1.hour
  ROLE_OPERATIONS = {
    "target" => %w[prepare start progress heartbeat stop complete fail],
    "collector" => %w[prepare start collect heartbeat stop artifact finalize fail],
    "load_generator" => %w[prepare start progress heartbeat stop complete fail]
  }.freeze

  # Starts a research repetition of an accepted manifest and its first attempt,
  # returning stable run and attempt identifiers. When the manifest declares
  # measurement instruments, their channels are reserved atomically and a lease
  # is acquired before the run exists; an uncommissioned or already-held channel
  # fails the start and creates no run. Idempotent when a repetition_index is
  # supplied: the same index returns the existing run without re-reserving.
  def create
    return unless authorize_project!("experiments:write")

    manifest = project_manifests.find(nested_manifest_id)
    return unless authorize_plan_owner!(manifest.plan)
    unless manifest.state == "accepted"
      return render json: { error: "manifest_not_accepted" }, status: :unprocessable_entity
    end

    requested_index = params[:repetition_index].presence&.to_i
    created = false
    run = attempt = nil
    issued_grants = []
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
          reservation = reserve_resources!(manifest, run)
          issued_grants = issue_grants!(manifest, attempt, reservation) if reservation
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
    render json: { run: run_json(run, detailed: true), attempt: attempt_json(attempt),
      grants: issued_grants.map { |grant, secret| grant_secret_json(grant, secret) } },
      status: created ? :created : :ok
  end

  def update
    return unless authorize_project!("experiments:write")

    run = project_runs.find_by!(public_id: params[:run_id])
    return unless authorize_plan_owner!(run.manifest.plan)
    return render json: { error: "invalid_state" }, status: :unprocessable_entity unless params[:state] == "cancelled"

    run.transition_to!(:cancelled)
    release_reservation!(run)
    AuditEvent.record!(actor: Current.user, project: current_project, action: "run:cancel",
      outcome: "allowed", resource: run, ip_address: request.remote_ip)
    render json: { run: run_json(run) }
  end

  private
    # Reserves the manifest's declared instrument channels for this run and leases
    # them, returning the reservation (or nil when the manifest declares no
    # instruments). Resources::Reservation refuses uncommissioned or already-held
    # channels, which rolls back the enclosing transaction (and the new run).
    def reserve_resources!(manifest, run)
      refs = manifest_instrument_refs(manifest)
      return nil if refs.empty?

      reservation = Resources::Reservation.reserve!(resource_refs: refs, held_by: held_by(run), project: current_project)
      reservation.acquire_lease!(ttl: LEASE_TTL)
      reservation
    end

    # Issues an opaque attempt grant per declared participant role over the run's
    # lease, each scoped to its machine identity, the attempt, permitted
    # resources, and permitted operations. Returns [[grant, secret], ...].
    def issue_grants!(manifest, attempt, reservation)
      lease = reservation.current_lease
      channels = manifest_instrument_refs(manifest)
      resources = (manifest.content || {})["resources"] || {}

      participants(resources, channels).map do |role, machine_identity, resource_refs|
        grant, secret = lease.issue_grant!(machine_identity: machine_identity, role: role,
          attempt_ref: attempt.public_id, resource_refs: resource_refs,
          operations: ROLE_OPERATIONS.fetch(role), ttl: LEASE_TTL)
        AuditEvent.record!(actor: Current.user, project: current_project, action: "grant:issue",
          outcome: "allowed", resource: grant, ip_address: request.remote_ip)
        [ grant, secret ]
      end
    end

    def participants(resources, channels)
      specs = []
      specs << [ "target", resources["target"], [ resources["target"] ] ] if resources["target"].present?
      specs << [ "collector", resources["collector_host"], channels + [ resources["collector_host"] ] ] if resources["collector_host"].present?
      specs << [ "load_generator", resources["load_generator"], [ resources["load_generator"] ] ] if resources["load_generator"].present?
      specs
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

    # Each run's most recent result, in one query, keyed by run id.
    def latest_results(run_ids)
      Experiments::Result.where(run_id: run_ids).order(:created_at).index_by(&:run_id)
    end

    # A list row: the run, its latest attempt state, and its latest result
    # summary (nil before a result exists), so a client can show run history
    # without fetching each run.
    def run_summary_json(run, result)
      latest_attempt = run.attempts.max_by(&:sequence)
      run_json(run).merge(
        attempt_count: run.attempts.size,
        latest_attempt_state: latest_attempt&.state,
        latest_result: result && {
          public_id: result.public_id, measurement_outcome: result.measurement_outcome,
          measurement_class: result.measurement_class, gross_energy_j: result.gross_energy_j,
          coverage: result.coverage, created_at: result.created_at
        }
      )
    end

    def attempt_json(attempt)
      return nil if attempt.nil?

      { public_id: attempt.public_id, sequence: attempt.sequence, state: attempt.state,
        started_at: attempt.started_at, finished_at: attempt.finished_at }
    end

    # The secret is returned once here and never stored or shown again.
    def grant_secret_json(grant, secret)
      { role: grant.role, machine_identity: grant.machine_identity, secret: secret,
        attempt_ref: grant.attempt_ref, resource_refs: grant.resource_refs,
        operations: grant.operations, expires_at: grant.expires_at }
    end
end
