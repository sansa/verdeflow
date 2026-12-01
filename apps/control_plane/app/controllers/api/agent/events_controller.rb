# A participant reports an attempt operation by presenting its grant. The grant
# is authorized (machine identity, permitted operation, lease fencing, expiry,
# revocation); a stale, fenced, cancelled, or wrong-machine agent cannot change
# state. Accepted reports are recorded as participant events, and cross-host
# coordination (#13/#36, see Coordination) is enforced:
#
# - `prepare` acknowledges the attempt and carries the participant's clock
#   sample (source_utc). No participant may `start` until every participant has
#   acknowledged; the target may not start its workload until every collector is
#   acquiring. The target's `start`/`stop` source timestamps define the window.
# - A repeated command_id is a duplicate: acknowledged, changes nothing.
# - Once the attempt has concluded, a late report changes nothing (409).
# - `complete` concludes the attempt only when every participant has completed
#   (the collector completes by uploading its measurement); `fail` from any
#   participant fails the attempt. Concluding releases the run's reservation.
# - A load generator may `start` only once the target is running (409
#   target_not_running); the target may not `stop` while the load is still
#   applied (409 load_still_applied). The load period then defines the window.
# - `heartbeat` reports liveness during long phases; each needs its own
#   command_id, and after the attempt concludes it is refused (attempt_concluded)
#   so the agent stops sending.
# - An optional `detail` object (at most DETAIL_MAX_BYTES of JSON) is recorded
#   with the event, e.g. the load generator's load summary on `complete`. It is
#   evidence about the run, never a state change.
class Api::Agent::EventsController < Api::Agent::BaseController
  # progress, heartbeat, stop, collect, and artifact are recorded but drive no transition.
  TERMINAL_OPERATIONS = %w[complete fail].freeze
  DETAIL_MAX_BYTES = 4096

  def create
    return unless require_grant_bearer!

    attempt = Experiments::Attempt.find_by!(public_id: params[:attempt_id])
    machine_identity = params.require(:machine_identity)
    operation = params.require(:operation)

    grant = Resources::AttemptGrant.authorize!(secret: grant_secret, machine_identity: machine_identity, operation: operation)
    unless grant.attempt_ref == attempt.public_id
      return render json: { error: "grant_attempt_mismatch" }, status: :forbidden
    end

    attempt.with_lock do
      coordination = Coordination.new(attempt)
      if duplicate?(attempt, grant.role)
        return respond(attempt, operation, duplicate: true)
      end
      if Experiments::Attempt::TERMINAL_STATES.include?(attempt.state)
        if operation != Coordination::HEARTBEAT && coordination.events_for(grant.role, operation).any?
          return respond(attempt, operation, duplicate: true)
        end

        return refuse("attempt_concluded", attempt, :conflict)
      end
      refusal = gate(coordination, grant.role, operation)
      return refuse(refusal[0], attempt, refusal[1], refusal[2]) if refusal

      record!(attempt, grant, operation)
      apply!(attempt, coordination.reload, operation)
    end
    AuditEvent.record!(actor: nil, project: nil, action: "agent:#{operation}",
      outcome: "allowed", resource: attempt, ip_address: request.remote_ip)
    respond(attempt, operation)
  rescue ActiveRecord::RecordInvalid
    render json: { error: "invalid_transition",
      attempt: { public_id: attempt.public_id, state: attempt.state } }, status: :unprocessable_entity
  rescue ArgumentError => error
    render json: { error: "invalid_parameter", detail: error.message }, status: :unprocessable_entity
  end

  private
    def duplicate?(attempt, role)
      command_id = params[:command_id].presence
      command_id && Experiments::ParticipantEvent.exists?(attempt_id: attempt.id, role: role, command_id: command_id)
    end

    # Coordination rules a report must satisfy; returns [error, status, extra] or nil.
    def gate(coordination, role, operation)
      case operation
      when "start"
        missing = coordination.missing_acknowledgements
        return [ "participants_not_ready", :conflict, { missing: missing } ] if missing.any?
        if role == "target" && (waiting = coordination.collectors_not_acquiring).any?
          return [ "collector_not_acquiring", :conflict, { waiting: waiting } ]
        end
        if role == "load_generator" && coordination.load_generator_waiting?
          return [ "target_not_running", :conflict, { waiting: [ "target" ] } ]
        end
      when "warmup"
        # Untimed load before the window: only against a running target.
        if role == "load_generator" && coordination.load_generator_waiting?
          return [ "target_not_running", :conflict, { waiting: [ "target" ] } ]
        end
      when "stop"
        return [ "stop_before_start", :unprocessable_entity, {} ] unless coordination.started?(role)
        if role == "target" && coordination.load_still_applied?
          return [ "load_still_applied", :conflict, { waiting: [ "load_generator" ] } ]
        end
      when "complete"
        return [ "complete_before_start", :unprocessable_entity, {} ] unless coordination.started?(role)
      end
      nil
    end

    def record!(attempt, grant, operation)
      Experiments::ParticipantEvent.create!(
        attempt_id: attempt.id, role: grant.role, machine_identity: grant.machine_identity, operation: operation,
        command_id: params[:command_id].presence, source_utc: parse_time(params[:source_utc]),
        rtt_s: params[:rtt_s].presence && Float(params[:rtt_s]), received_at: Time.current,
        payload: detail || {}
      )
    end

    # The optional `detail` object, bounded in size; nil when absent.
    def detail
      raw = params[:detail]
      return nil if raw.blank?
      raise ArgumentError, "detail must be a JSON object" unless raw.respond_to?(:permit!)

      value = raw.permit!.to_h
      raise ArgumentError, "detail exceeds #{DETAIL_MAX_BYTES} bytes" if value.to_json.bytesize > DETAIL_MAX_BYTES

      value
    end

    def apply!(attempt, coordination, operation)
      case operation
      when "start"
        attempt.transition_to!(:running) if attempt.state == "pending"
      when "complete"
        if coordination.all_complete?
          attempt.transition_to!(:succeeded)
          RunConclusion.conclude!(attempt.reload)
        end
      when "fail"
        attempt.transition_to!(:failed)
        RunConclusion.conclude!(attempt.reload)
      end
    end

    def parse_time(value)
      return nil if value.blank?

      Time.iso8601(value.to_s)
    rescue ArgumentError
      raise ArgumentError, "source_utc must be an ISO 8601 UTC timestamp"
    end

    def refuse(error, attempt, status, extra = {})
      render json: { error: error, attempt: { public_id: attempt.public_id, state: attempt.state } }.merge(extra),
        status: status
    end

    def respond(attempt, operation, duplicate: false)
      render json: { allowed: true, operation: operation, duplicate: duplicate,
        attempt: { public_id: attempt.public_id, state: attempt.reload.state } }
    end
end
