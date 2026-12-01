# A participant reports an attempt operation by presenting its grant. The grant
# is authorized (machine identity, permitted operation, lease fencing, expiry,
# revocation) and, when it maps to a state change, the attempt transition is
# applied server-side. A terminal report (complete / fail) also concludes the
# run and releases its reservation. A stale, fenced, cancelled, or wrong-machine agent cannot
# change state.
class Api::Agent::EventsController < Api::Agent::BaseController
  # progress and stop are heartbeats; they authorize but drive no transition.
  OPERATION_TRANSITIONS = { "start" => "running", "complete" => "succeeded", "fail" => "failed" }.freeze
  # A terminal report concludes the run and frees its reservation (#100).
  TERMINAL_OPERATIONS = %w[complete fail].freeze

  def create
    return unless require_grant_bearer!

    attempt = Experiments::Attempt.find_by!(public_id: params[:attempt_id])
    machine_identity = params.require(:machine_identity)
    operation = params.require(:operation)

    grant = Resources::AttemptGrant.authorize!(secret: grant_secret, machine_identity: machine_identity, operation: operation)
    unless grant.attempt_ref == attempt.public_id
      return render json: { error: "grant_attempt_mismatch" }, status: :forbidden
    end

    apply_transition!(attempt, operation)
    RunConclusion.conclude!(attempt.reload) if TERMINAL_OPERATIONS.include?(operation)
    AuditEvent.record!(actor: nil, project: nil, action: "agent:#{operation}",
      outcome: "allowed", resource: attempt, ip_address: request.remote_ip)
    render json: { allowed: true, operation: operation,
      attempt: { public_id: attempt.public_id, state: attempt.state } }
  rescue ActiveRecord::RecordInvalid
    render json: { error: "invalid_transition",
      attempt: { public_id: attempt.public_id, state: attempt.state } }, status: :unprocessable_entity
  end

  private
    def apply_transition!(attempt, operation)
      target = OPERATION_TRANSITIONS[operation]
      return if target.nil? || attempt.state == target # heartbeat or idempotent re-report

      attempt.transition_to!(target)
    end
end
