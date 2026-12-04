# Run activity summaries for plans and their manifests, for the project page's
# plan cards and the plan detail page. Grouped queries, not one per row.
#
# Outcome counts use each run's latest result. Energy statistics use only runs
# whose latest result is `valid`: a partial or failed measurement covers less
# than the intended window (or nothing), so averaging it in would misstate the
# energy. Means are per manifest only: manifests of one plan may measure
# different things, so no plan-wide mean energy is reported.
class PlanActivity
  IN_PROGRESS = %w[pending active].freeze

  # {plan_id => {manifests:, accepted_manifests:, runs:, active_runs:, last_run_state:, last_run_at:}}
  def self.for_plans(plans)
    ids = plans.map(&:id)
    runs = Experiments::Run.joins(:manifest).where(experiments_manifests: { plan_id: ids })
    run_counts = runs.group("experiments_manifests.plan_id").count
    active = runs.where(state: IN_PROGRESS).group("experiments_manifests.plan_id").count
    latest = latest_by(runs, "experiments_manifests.plan_id")
    manifests = Experiments::Manifest.where(plan_id: ids).group(:plan_id).count
    accepted = Experiments::Manifest.where(plan_id: ids, state: "accepted").group(:plan_id).count
    ids.index_with do |id|
      { manifests: manifests[id] || 0, accepted_manifests: accepted[id] || 0, runs: run_counts[id] || 0,
        active_runs: active[id] || 0, last_run_state: latest[id]&.state, last_run_at: latest[id]&.updated_at&.utc&.iso8601 }
    end
  end

  # {manifest_id => {runs:, active_runs:, finished_runs:, failed_runs:, last_run_state:, last_run_at:,
  #                  outcomes: {valid:, partial:, failed:}, valid_n:, mean_energy_j:, sd_energy_j:}}
  def self.for_manifests(manifests)
    ids = manifests.map(&:id)
    runs = Experiments::Run.where(manifest_id: ids).to_a
    latest_results = Experiments::Result.where(run_id: runs.map(&:id)).order(:created_at).index_by(&:run_id)
    runs.group_by(&:manifest_id).then do |by_manifest|
      ids.index_with do |id|
        list = by_manifest[id] || []
        last = list.max_by { |run| [ run.updated_at, run.id ] }
        results = list.filter_map { |run| latest_results[run.id] }
        # Mean energy over loaded whole-mix runs only: idle baselines, warm-up
        # (prime) runs, and per-request profile runs (each a different request
        # type) would make the mean meaningless.
        mix_runs = list.select { |run| run.condition == "load" && run.request_index.nil? }
        energies = mix_runs.filter_map { |run| latest_results[run.id] }
          .select { |r| r.measurement_outcome == "valid" && r.gross_energy_j }.map { |r| r.gross_energy_j.to_f }
        mean = energies.any? ? energies.sum / energies.size : nil
        sd = energies.size >= 2 ? Math.sqrt(energies.sum { |e| (e - mean)**2 } / (energies.size - 1)) : nil
        { runs: list.size, active_runs: list.count { |r| IN_PROGRESS.include?(r.state) },
          finished_runs: list.count { |r| r.state == "finished" }, failed_runs: list.count { |r| r.state == "failed" },
          last_run_state: last&.state, last_run_at: last&.updated_at&.utc&.iso8601,
          outcomes: %w[valid partial failed].index_with { |o| results.count { |r| r.measurement_outcome == o } },
          valid_n: energies.size, mean_energy_j: mean&.round(6), sd_energy_j: sd&.round(6),
          per_request: list.any? { |run| run.request_index } }
      end
    end
  end

  def self.latest_by(runs, column)
    runs.select("DISTINCT ON (#{column}) #{column} AS group_id, experiments_runs.state, experiments_runs.updated_at")
      .reorder(Arel.sql("#{column}, experiments_runs.updated_at DESC, experiments_runs.id DESC"))
      .to_h { |run| [ run.group_id, run ] }
  end
end
