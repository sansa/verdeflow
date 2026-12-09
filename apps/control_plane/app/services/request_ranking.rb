# Energy per request type for a per-request profile (#26), computed on the
# server for the PDF reports, as the manifest page computes it in the browser
# (apps/ui/src/stats.ts requestEnergy): each request runs on its own against
# its repetition's idle baseline, so its net energy per request is measured.
# Rows are ranked most expensive first; Worst / Best are marked only when that
# request is clearly separated from every other (Welch 95% CI excludes zero).
class RequestRanking
  Row = Struct.new(:index, :name, :method, :path, :values, :energy, :median, :outliers, :p50, :p95, :p99, :rps,
    :requests, :errors, :late, :badge, keyword_init: true)

  def self.for(manifest, runs: manifest.runs.includes(:attempts, :series, :manifest).to_a)
    new(manifest, runs).rows
  end

  def initialize(manifest, runs)
    @manifest = manifest
    @runs = runs
  end

  def rows
    metrics = RunMetrics.for(@runs)
    requests = Array(@manifest.content&.dig("workload", "config", "requests"))
    # As on the page: loaded runs of a request whose latest result is valid.
    results = Experiments::Result.where(run_id: @runs.map(&:id)).order(:created_at).index_by(&:run_id)
    groups = @runs.select { |r| (r.condition.presence || "load") == "load" && r.request_index && results[r.id]&.measurement_outcome == "valid" }
      .group_by(&:request_index)
    rows = groups.map do |index, group|
      loads = group.filter_map { |r| metrics[r.id][:load] }.select { |l| l.is_a?(Hash) }
      values = group.filter_map { |r| metrics[r.id][:net_mj_per_request] }
      request = requests[index] || {}
      Row.new(
        index: index, name: group.first && metrics[group.first.id][:request_name] || "request #{index + 1}",
        method: request["method"], path: request["path"], values: values,
        energy: RankingStats.summarize(values), median: RankingStats.median(values),
        outliers: RankingStats.outlier_indices(values).map { |i| values[i] },
        p50: avg(loads.map { |l| l.dig("latency_ms", "p50") }), p95: avg(loads.map { |l| l.dig("latency_ms", "p95") }),
        p99: avg(loads.map { |l| l.dig("latency_ms", "p99") }), rps: avg(loads.map { |l| l["rps"] }),
        requests: loads.sum { |l| l["requests"].to_i }, errors: loads.sum { |l| l["http_errors"].to_i + l["transport_errors"].to_i },
        late: loads.sum { |l| l["late"].to_i })
    end
    rows.sort_by! { |r| -(r.energy[:mean] || -Float::INFINITY) }
    mark_clear_extremes(rows)
    rows
  end

  private
    def avg(xs)
      xs = xs.compact.map(&:to_f)
      xs.empty? ? nil : xs.sum / xs.size
    end

    def mark_clear_extremes(rows)
      known = rows.select { |r| r.energy[:mean] }
      return if known.size < 2

      worst = known.first
      best = known.last
      worse = ->(a, b) { (d = RankingStats.welch(b.values, a.values)) && d[:lo] > 0 } # a − b > 0
      worst.badge = "Worst" if (known - [ worst ]).all? { |o| worse.call(worst, o) }
      best.badge = "Best" if (known - [ best ]).all? { |o| worse.call(o, best) }
    end
end
