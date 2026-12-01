# GET /api/agent/attempts/:attempt_id/load_spec?machine_identity=...
# The load generator fetches what to send (LoadSpec) by presenting its grant:
# the request mix, warm-up, window, and whether this run is an idle baseline.
class Api::Agent::LoadSpecsController < Api::Agent::BaseController
  def show
    return unless require_grant_bearer!

    attempt = Experiments::Attempt.find_by!(public_id: params[:attempt_id])
    grant = Resources::AttemptGrant.authorize!(secret: grant_secret, machine_identity: params.require(:machine_identity),
      operation: "prepare")
    unless grant.attempt_ref == attempt.public_id && grant.role == "load_generator"
      return render json: { error: "grant_attempt_mismatch" }, status: :forbidden
    end

    render json: LoadSpec.for(attempt.run)
  rescue LoadSpec::NotApplicable => error
    render json: { error: "no_load_workload", detail: error.message }, status: :unprocessable_entity
  end
end
