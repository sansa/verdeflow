# Agent-side real measurement (#85): a collector agent on the acquisition host
# fetches its measurement spec, runs the measure pipeline locally, and uploads
# the samples here. Every contact is authorized by the collector's attempt grant
# (machine identity, permitted operation, the commissioned channel, lease
# fencing, expiry, revocation), so a stale, fenced, or wrong-machine agent cannot
# produce a result.
#
# The control plane does not trust a result computed on the agent's host: it
# seals the uploaded canonical samples (and native readings) as evidence and
# recomputes the result from the sealed bytes with the analysis worker. The
# stream must match the commissioned channel's capability, so a collector can
# never upgrade, say, software_estimated data to hardware_measured. Execution
# lifecycle (attempt state) stays separate from measurement validity (the
# result's outcome): a partial or failed measurement still finalizes the attempt.
class Api::Agent::MeasurementsController < Api::Agent::BaseController
  MAX_CANONICAL_BYTES = 64.megabytes # matches the analysis worker's input bound
  CAPABILITY_KEYS = %w[measurement_class observable boundary].freeze

  # GET /api/agent/attempts/:attempt_id/measurement_spec?machine_identity=...
  # The spec is the stdin document for `verdeflow_collector.measure`.
  def spec
    return unless require_grant_bearer!

    attempt, channel_ref = authorized_collector(operation: "prepare")
    return if attempt.nil?

    render json: ManifestSpec.for(attempt.run.manifest, run: attempt.run, attempt: attempt)
      .merge(channel_ref: channel_ref)
  end

  # POST /api/agent/attempts/:attempt_id/measurements
  # Body: {machine_identity, measurement: {canonical_samples, raw?, acquisition?}}
  def create
    return unless require_grant_bearer!

    attempt, channel_ref = authorized_collector(operation: "finalize")
    return if attempt.nil?

    existing = Experiments::Result.where(attempt_id: attempt.id).order(:created_at).last
    return render json: measurement_json(attempt, existing) if existing # idempotent re-upload

    unless attempt.state == "running"
      return render json: { error: "attempt_not_running", attempt: attempt_json(attempt) }, status: :unprocessable_entity
    end

    canonical = measurement_payload["canonical_samples"]
    error = canonical_error(canonical, channel_ref)
    return render json: { error: error }, status: :unprocessable_entity if error

    result = ingest!(attempt, canonical, measurement_payload["raw"], measurement_payload["acquisition"])
    AuditEvent.record!(actor: nil, project: nil, action: "agent:finalize",
      outcome: "allowed", resource: attempt, ip_address: request.remote_ip)
    render json: measurement_json(attempt, result), status: :created
  rescue AnalysisRunner::AnalysisError => error
    Rails.logger.error("agent measurement analysis failed for #{params[:attempt_id]}: #{error.message}")
    render json: { error: "analysis_failed" }, status: :service_unavailable
  rescue MeasurementEvidence::NotRetained, SystemCallError => error
    Rails.logger.error("agent measurement evidence not retained for #{params[:attempt_id]}: #{error.message}")
    render json: { error: "evidence_not_retained" }, status: :service_unavailable
  end

  private
    # Authorizes the grant as this attempt's collector over the manifest's
    # channel. Returns [attempt, channel_ref], or renders a refusal and returns nil.
    def authorized_collector(operation:)
      attempt = Experiments::Attempt.find_by!(public_id: params[:attempt_id])
      channel_ref = manifest_channel_ref(attempt.run.manifest)
      if channel_ref.nil?
        render json: { error: "no_commissioned_channel" }, status: :unprocessable_entity
        return nil
      end

      grant = Resources::AttemptGrant.authorize!(secret: grant_secret,
        machine_identity: params.require(:machine_identity), operation: operation, resource_ref: channel_ref)
      unless grant.attempt_ref == attempt.public_id
        render json: { error: "grant_attempt_mismatch" }, status: :forbidden
        return nil
      end
      unless grant.role == "collector"
        render json: { error: "operation_not_permitted" }, status: :forbidden
        return nil
      end

      [ attempt, channel_ref ]
    end

    def manifest_channel_ref(manifest)
      (manifest.content || {}).dig("measurement", "instruments", 0, "resource_id").presence
    end

    def measurement_payload
      @measurement_payload ||= begin
        value = params.to_unsafe_h["measurement"]
        value.is_a?(Hash) ? value : {}
      end
    end

    # The canonical stream must be bounded, be for this channel, and declare the
    # commissioned channel's trust class, observable, and boundary.
    def canonical_error(canonical, channel_ref)
      return "missing_canonical_samples" unless canonical.is_a?(Hash) && canonical["stream"].is_a?(Hash)
      return "canonical_samples_too_large" if JSON.generate(canonical).bytesize > MAX_CANONICAL_BYTES

      stream = canonical["stream"]
      return "channel_mismatch" unless stream.dig("source", "channel_ref") == channel_ref

      capability = Resources::Channel.find_by!(resource_id: channel_ref).capability
      return "capability_mismatch" unless CAPABILITY_KEYS.all? { |key| stream[key] == capability[key] }

      nil
    end

    # The result is analyzed over the coordinated window (when there is a target)
    # and capped by the coordination verdict as well as the collector's own
    # acquisition verdict. The attempt concludes only once every participant
    # has completed; the collector completes here.
    def ingest!(attempt, canonical, raw, acquisition)
      run = attempt.run
      coordination = Coordination.new(attempt)
      verdict = coordination.verdict(collector_t0_utc: canonical.dig("stream", "t0_utc"))
      offsets = verdict["window_offsets"]
      ActiveRecord::Base.transaction do
        artifact, bytes = MeasurementEvidence.seal_canonical!(run: run, attempt: attempt, canonical: canonical)
        if raw.present?
          MeasurementEvidence.seal!(run: run, attempt: attempt, kind: MeasurementEvidence::NATIVE_KIND,
            document: raw, boundary: artifact.measurement_boundary)
        end
        document = AnalysisRunner.run(bytes, run_id: run.public_id, attempt_id: attempt.public_id,
          window_s: offsets ? (offsets[1] - offsets[0]) : run.manifest.content&.dig("method", "measurement_window_s"),
          window_offsets: offsets, canonical_artifact_digest: "sha256:#{artifact.sha256}",
          acquisition: merge_verdict(acquisition.is_a?(Hash) ? acquisition : nil, verdict))
        result, = Experiments::Result.ingest!(attempt: attempt, document: document, artifact: artifact)

        Experiments::ParticipantEvent.create!(attempt_id: attempt.id, role: "collector",
          machine_identity: params[:machine_identity], operation: "finalize", received_at: Time.current)
        if coordination.reload.all_complete?
          attempt.transition_to!(:succeeded)
          RunConclusion.conclude!(attempt)
        end
        result
      end
    end

    # The collector's acquisition verdict, made no better than the coordination
    # verdict (missing window, unbounded clock relation, failed participant).
    def merge_verdict(acquisition, verdict)
      return acquisition if verdict["cap"] == "success" && verdict["flags"].empty?

      order = %w[success partial failed]
      base = acquisition || { "outcome" => "success", "flags" => [], "failure" => nil }
      outcome = order[[ order.index(base["outcome"]) || 0, order.index(verdict["cap"]) ].max]
      failure = base["failure"] || (verdict["cap"] == "failed" ? { "kind" => verdict["flags"].first } : nil)
      base.merge("outcome" => outcome, "flags" => (Array(base["flags"]) + verdict["flags"]).uniq, "failure" => failure)
    end

    def attempt_json(attempt)
      { public_id: attempt.public_id, state: attempt.state }
    end

    def measurement_json(attempt, result)
      { attempt: attempt_json(attempt),
        result: { public_id: result.public_id, measurement_outcome: result.measurement_outcome,
          measurement_class: result.measurement_class, gross_energy_j: result.gross_energy_j,
          coverage: result.coverage, artifact_id: result.artifact&.public_id } }
    end
end
