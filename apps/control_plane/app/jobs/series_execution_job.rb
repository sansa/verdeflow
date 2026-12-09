# Executes a series (#26): starts its runs one at a time in the recorded order.
# A manifest whose target is a container image is first deployed on its target
# machine (DeploymentRunner, #65); the runs start only once it is ready.
# A coordinated run (the manifest declares participants) is driven by local
# vf-agent processes (AgentLauncher); a one-click estimator run is executed in
# place (RunExecutionJob). Between runs it waits method.cooldown_s. Once both
# runs of a repetition exist, the loaded run is linked to its baseline. A
# prime run (repetition 0, method.series_warmup_s) goes first and warms the
# service; it is linked to nothing and excluded from statistics.
# Cancellation is checked between runs; a failed run does not stop the series.
# If a run's agents exit without concluding its attempt (a crash, or killed at
# the deadline), the attempt is failed and the run concluded here, which frees
# its channels, so the next run can reserve them.
# However the series ends, the next queued series (SeriesQueue) is started.
class SeriesExecutionJob < ApplicationJob
  queue_as :default

  def perform(series_public_id)
    series = Experiments::Series.find_by!(public_id: series_public_id)
    return unless %w[pending running].include?(series.state)

    series.update!(state: "running", started_at: Time.current)
    manifest = series.manifest
    # The software under test runs from the manifest's pinned image: deploy it
    # on the target machine and wait until it is ready before any run (#65).
    if DeploymentRunner.deployable?(manifest)
      DeploymentRunner.wait!(DeploymentRunner.start!(manifest, series: series, requested_by: User.find_by(id: series.created_by_id)))
    end
    project = manifest.plan.project
    actor = User.find_by(id: series.created_by_id)
    cooldown = manifest.content&.dig("method", "cooldown_s").to_f

    while (step = series.reload.next_step)
      return series.update!(state: "cancelled", finished_at: Time.current) if series.cancel_requested

      started = RunStarter.new(manifest, actor: actor, project: project)
        .start!(series: series, series_position: step["position"], condition: step["condition"],
          request_index: step["request_index"])
      series.update!(position: series.position + 1)
      execute(started, series)
      conclude_if_open(started)
      link_baseline(series, step["repetition"]) if step["repetition"].to_i.positive?
      sleep cooldown if cooldown.positive? && series.next_step
    end
    series.update!(state: series.cancel_requested ? "cancelled" : "finished", finished_at: Time.current)
  rescue StandardError => error
    Rails.logger.error("SeriesExecutionJob #{series_public_id}: #{error.class}: #{error.message}")
    series&.update_columns(state: "failed", error: "#{error.class}: #{error.message}".truncate(500), finished_at: Time.current)
  ensure
    SeriesQueue.advance! unless series&.reload&.state == "running"
  end

  private
    def execute(started, series)
      if !started.participants?
        RunExecutionJob.perform_now(started.run.public_id)
      else
        AgentLauncher.new(started, log_dir: Rails.root.join("tmp", "series", series.public_id).to_s).run!
      end
    end

    def conclude_if_open(started)
      # A device agent that never claimed its role must not pick it up later.
      Resources::AgentAssignment.pending.where(attempt_ref: started.attempt.public_id).update_all(state: "expired")
      attempt = started.attempt.reload
      return unless %w[pending running].include?(attempt.state)

      attempt.transition_to!(:failed)
      Resources::AttemptGrant.where(attempt_ref: attempt.public_id, state: "active").update_all(state: "revoked")
      RunConclusion.conclude!(attempt.reload)
    end

    def link_baseline(series, repetition)
      positions = series.plan.select { |s| s["repetition"] == repetition }.map { |s| s["position"] }
      runs = series.runs.where(series_position: positions).to_a
      baseline = runs.find { |r| r.condition == "baseline" }
      return unless baseline

      runs.select { |r| r.condition == "load" && r.baseline_run_id.nil? }.each { |r| r.update!(baseline_run: baseline) }
    end
end
