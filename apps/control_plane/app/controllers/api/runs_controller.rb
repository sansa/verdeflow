class Api::RunsController < Api::BaseController
  def index
    return unless authorize_project!("experiments:read")

    manifest = project_manifests.find(nested_manifest_id)
    render json: runs_page_json(RunsQuery.new(manifest.runs, params).page)
  rescue ArgumentError => error
    render json: { error: "invalid_parameter", detail: error.message }, status: :unprocessable_entity
  end

  # GET /projects/:pid/plans/:plan_id/runs: every run of the plan's manifests,
  # filtered, sorted, and paginated like a manifest's runs (each with its
  # manifest revision).
  def plan_index
    return unless authorize_project!("experiments:read")

    plan = Experiments::Plan.where(project_id: current_project.id).find_by!(public_id: params[:plan_id])
    scope = Experiments::Run.where(manifest_id: plan.manifests.select(:id))
    render json: runs_page_json(RunsQuery.new(scope, params).page)
  rescue ArgumentError => error
    render json: { error: "invalid_parameter", detail: error.message }, status: :unprocessable_entity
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

    started = begin
      RunStarter.new(manifest, actor: Current.user, project: current_project, ip_address: request.remote_ip)
        .start!(repetition_index: params[:repetition_index].presence&.to_i)
    rescue Resources::Reservation::ResourceUnavailable => error
      return render json: { error: "resource_unavailable", resource: error.resource_ref, detail: error.message },
        status: :unprocessable_entity
    rescue Resources::Reservation::Conflict => error
      return render json: { error: "resource_conflict", resource: error.resource_ref, detail: error.message },
        status: :conflict
    end

    render json: { run: run_json(started.run, detailed: true), attempt: attempt_json(started.attempt),
      grants: started.grants.map { |grant, secret| grant_secret_json(grant, secret) } },
      status: started.created ? :created : :ok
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



    def release_reservation!(run)
      Resources::Reservation.where(held_by: held_by(run), state: "active").find_each(&:release!)
    end


    def held_by(run) = RunStarter.held_by(run)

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
        state: run.state, condition: run.condition, created_at: run.created_at, updated_at: run.updated_at }
      if detailed
        json.merge!(RunMetrics.for([ run ])[run.id].slice(:series_id, :series_name, :series_label, :series_position, :request_index, :request_name, :baseline_run_id, :mean_power_w,
          :window_s, :baseline_mean_power_w, :net_power_w, :net_energy_j, :net_mj_per_request))
      end
      json[:attempts] = run.attempts.order(:sequence).map { |attempt| attempt_json(attempt) } if detailed
      json
    end

    # Each run's most recent result, in one query, keyed by run id.
    # A page of RunsQuery results with each run's summary and comparison figures.
    # Shared with Api::PlansController#runs.
    def runs_page_json(page)
      runs = page.runs
      ActiveRecord::Associations::Preloader.new(records: runs, associations: [ :attempts, :series, :manifest ]).call
      latest = latest_results(runs.map(&:id))
      metrics = RunMetrics.for(runs)
      { runs: runs.map { |run| run_summary_json(run, latest[run.id]).merge(metrics[run.id]).merge(revision: run.manifest.revision) },
        pagination: page.pagination, unfiltered_total: page.unfiltered_total, sort: page.sort, dir: page.dir,
        series_options: page.series_options, outcome_counts: page.outcome_counts }
    end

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
