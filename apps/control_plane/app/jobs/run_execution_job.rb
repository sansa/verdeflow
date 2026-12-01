# Executes a run's software-estimator measurement: runs the measurement
# subprocess, seals (and stores) the canonical samples and native readings as
# artifacts, ingests the energy
# result, and advances the attempt. Execution lifecycle (attempt state) is kept
# separate from measurement validity (the result's outcome).
class RunExecutionJob < ApplicationJob
  queue_as :default

  def perform(run_public_id)
    run = Experiments::Run.joins(:manifest).find_by!(public_id: run_public_id)
    attempt = run.attempts.order(:sequence).last
    return if attempt.nil?

    attempt.transition_to!(:running) if attempt.state == "pending"
    spec = ManifestSpec.for(run.manifest, run: run, attempt: attempt)
    output = MeasureRunner.run(spec)

    artifact, = MeasurementEvidence.seal_canonical!(run: run, attempt: attempt, canonical: output.fetch("canonical_samples"))
    if output["raw"].present?
      MeasurementEvidence.seal!(run: run, attempt: attempt, kind: MeasurementEvidence::NATIVE_KIND,
        document: output["raw"], boundary: artifact.measurement_boundary)
    end
    Experiments::Result.ingest!(attempt: attempt, document: output.fetch("result"), artifact: artifact)

    attempt.transition_to!(:succeeded)
    run.transition_to!(:finished) if run.state == "active"
  rescue StandardError => error
    Rails.logger.error("RunExecutionJob failed for #{run_public_id}: #{error.class}: #{error.message}")
    fail_attempt(attempt)
  end

  private
    def fail_attempt(attempt)
      return if attempt.nil?

      attempt.reload
      attempt.transition_to!(:failed) if %w[pending running].include?(attempt.state)
    rescue StandardError
      nil
    end
end
