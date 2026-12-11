# Per-run figures for comparison (#26), for the runs list and the raw-data
# export: the run's condition and series position, the load the load generator
# applied (its `complete` detail), the latest result's mean power and window,
# and, for a loaded run paired with an idle baseline, the net figures:
#
#   net power  = loaded mean power - baseline mean power
#   net energy = net power x loaded window
#   net energy per request = net energy / requests sent in the window
#
# Net figures need both results to be valid; otherwise they are nil. Power, not
# energy, is subtracted because the two windows differ slightly in length.
module RunMetrics
  def self.for(runs)
    runs = runs.to_a
    baseline_ids = runs.filter_map(&:baseline_run_id)
    all_ids = (runs.map(&:id) + baseline_ids).uniq
    results = Experiments::Result.where(run_id: all_ids).order(:created_at).index_by(&:run_id)
    baselines = Experiments::Run.where(id: baseline_ids).index_by(&:id)
    loads = load_summaries(runs)
    mixes = runs.map(&:manifest).uniq.to_h { |m| [ m.id, Array(m.content&.dig("workload", "config", "requests")) ] }

    runs.to_h do |run|
      result = results[run.id]
      power, window = power_and_window(result)
      metrics = {
        condition: run.condition, series_id: run.series&.public_id, series_name: run.series&.name, series_label: run.series&.label,
        series_position: run.series_position,
        request_index: run.request_index,
        request_name: (LoadSpec.request_name(mixes[run.manifest_id][run.request_index]) if run.request_index && mixes[run.manifest_id][run.request_index]),
        baseline_run_id: baselines[run.baseline_run_id]&.public_id,
        mean_power_w: power, window_s: window, load: loads[run.id]
      }
      base_result = results[run.baseline_run_id]
      base_power, = power_and_window(base_result)
      if run.condition == "load" && valid?(result) && valid?(base_result) && power && base_power && window
        net_power = power - base_power
        requests = loads[run.id]&.dig("requests").to_i
        metrics.merge!(baseline_mean_power_w: base_power.round(6), net_power_w: net_power.round(6),
          net_energy_j: (net_power * window).round(6),
          net_mj_per_request: requests.positive? ? (net_power * window / requests * 1000).round(6) : nil)
      end
      [ run.id, metrics ]
    end
  end

  def self.valid?(result) = result&.measurement_outcome == "valid"

  def self.power_and_window(result)
    return [ nil, nil ] if result.nil?

    window = result.document&.dig("window", "duration_s")&.to_f
    power = result.document&.dig("mean_power_w")&.to_f
    power ||= result.gross_energy_j.to_f / window if result.gross_energy_j && window&.positive?
    [ power, window ]
  end

  # The load generator's `complete` detail for each run's latest attempt.
  def self.load_summaries(runs)
    attempts = Experiments::Attempt.where(run_id: runs.map(&:id)).group_by(&:run_id).transform_values { |a| a.max_by(&:sequence) }
    events = Experiments::ParticipantEvent.where(attempt_id: attempts.values.map(&:id), role: "load_generator", operation: "complete")
      .index_by(&:attempt_id)
    attempts.transform_values { |attempt| events[attempt.id]&.payload.presence }
  end
end
