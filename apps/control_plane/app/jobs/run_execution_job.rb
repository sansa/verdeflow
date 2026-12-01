# Executes a run's software-estimator measurement: runs the measurement
# subprocess, seals the canonical samples as an artifact, ingests the energy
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

    artifact = seal_canonical_artifact(run, attempt, output.fetch("canonical_samples"))
    Experiments::Result.ingest!(attempt: attempt, document: output.fetch("result"), artifact: artifact)

    attempt.transition_to!(:succeeded)
    run.transition_to!(:finished) if run.state == "active"
  rescue StandardError => error
    Rails.logger.error("RunExecutionJob failed for #{run_public_id}: #{error.class}: #{error.message}")
    fail_attempt(attempt)
  end

  private
    def seal_canonical_artifact(run, attempt, canonical)
      bytes = JSON.generate(canonical)
      digest = Digest::SHA256.hexdigest(bytes)
      artifact = run.artifacts.create!(
        kind: "canonical_samples", attempt: attempt,
        measurement_boundary: canonical.dig("stream", "boundary"),
        expected_bytes: bytes.bytesize, expected_sha256: digest,
        storage_key: "artifacts/#{SecureRandom.uuid}"
      )
      artifact.seal!(byte_size: bytes.bytesize, sha256: digest)
      artifact
    end

    def fail_attempt(attempt)
      return if attempt.nil?

      attempt.reload
      attempt.transition_to!(:failed) if %w[pending running].include?(attempt.state)
    rescue StandardError
      nil
    end
end
