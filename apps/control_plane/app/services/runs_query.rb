# Server-side filtering, sorting, and pagination of a set of runs (a manifest's
# or a plan's), so long run histories are never sent whole. Each run is joined
# (LEFT JOIN LATERAL) to its latest result, latest attempt, the load
# generator's summary, and its paired baseline's latest result, so derived
# figures can be filtered and sorted in SQL:
#
#   filters: state, condition, attempt (latest attempt state), outcome (latest
#            result; "none" = no result yet), measurement_class, request_index,
#            started_from / started_to (ISO 8601; from inclusive, to exclusive)
#   sort:    started, repetition, state, outcome, energy, power, rps, p95,
#            net_mj (net energy per request), revision; dir asc | desc
#
# Net energy per request is computed the same way as RunMetrics: (loaded −
# baseline mean power) × loaded window ÷ requests, for a loaded run whose result
# and baseline result are both valid. Missing values sort last either way.
class RunsQuery
  SORTS = {
    "started" => "experiments_runs.created_at",
    "repetition" => "experiments_runs.repetition_index",
    "state" => "experiments_runs.state",
    "outcome" => "lr.measurement_outcome",
    "energy" => "lr.gross_energy_j",
    "power" => "lr_power",
    "rps" => "(ld.payload->>'rps')::float",
    "p95" => "(ld.payload->'latency_ms'->>'p95')::float",
    "net_mj" => "net_mj",
    "revision" => "experiments_manifests.revision"
  }.freeze
  DEFAULT_SORT = "started".freeze

  FILTERS = %w[state condition attempt outcome measurement_class request_index started_from started_to].freeze

  POWER = ->(alias_name) {
    "COALESCE((#{alias_name}.document->>'mean_power_w')::float, " \
      "#{alias_name}.gross_energy_j / NULLIF((#{alias_name}.document->'window'->>'duration_s')::float, 0))"
  }

  JOINS = <<~SQL.freeze
    INNER JOIN experiments_manifests ON experiments_manifests.id = experiments_runs.manifest_id
    LEFT JOIN LATERAL (
      SELECT r.id, r.measurement_outcome, r.measurement_class, r.gross_energy_j, r.document
      FROM experiments_results r WHERE r.run_id = experiments_runs.id ORDER BY r.created_at DESC LIMIT 1
    ) lr ON true
    LEFT JOIN LATERAL (
      SELECT a.state FROM experiments_attempts a WHERE a.run_id = experiments_runs.id ORDER BY a.sequence DESC LIMIT 1
    ) la ON true
    LEFT JOIN LATERAL (
      SELECT pe.payload FROM experiments_participant_events pe
      INNER JOIN experiments_attempts a2 ON a2.id = pe.attempt_id
      WHERE a2.run_id = experiments_runs.id AND pe.role = 'load_generator' AND pe.operation = 'complete'
      ORDER BY a2.sequence DESC, pe.id DESC LIMIT 1
    ) ld ON true
    LEFT JOIN LATERAL (
      SELECT r.measurement_outcome, r.gross_energy_j, r.document
      FROM experiments_results r WHERE r.run_id = experiments_runs.baseline_run_id ORDER BY r.created_at DESC LIMIT 1
    ) br ON true
  SQL

  # Derived columns, selected so they can be sorted on by alias.
  SELECTS = <<~SQL.freeze
    experiments_runs.*,
    #{POWER.call('lr')} AS lr_power,
    CASE WHEN experiments_runs.condition = 'load' AND lr.measurement_outcome = 'valid' AND br.measurement_outcome = 'valid'
              AND (ld.payload->>'requests')::float > 0
         THEN (#{POWER.call('lr')} - #{POWER.call('br')}) * (lr.document->'window'->>'duration_s')::float
              / (ld.payload->>'requests')::float * 1000
    END AS net_mj
  SQL

  Page = Struct.new(:runs, :pagination, :unfiltered_total, :sort, :dir)

  def initialize(scope, params)
    @scope = scope
    @params = params
  end

  def page(per_page_max: 100, per_page_default: 25)
    filtered = filter(base)
    total = filtered.count("experiments_runs.id")
    per_page = @params.fetch(:per_page, per_page_default).to_i.clamp(1, per_page_max)
    pages = [ (total.to_f / per_page).ceil, 1 ].max
    page = @params.fetch(:page, 1).to_i.clamp(1, pages)
    sort = SORTS.key?(@params[:sort]) ? @params[:sort] : DEFAULT_SORT
    dir = @params[:dir] == "asc" ? "ASC" : "DESC"
    order = Arel.sql("#{SORTS.fetch(sort)} #{dir} NULLS LAST, experiments_runs.id #{dir}")
    runs = filtered.select(Arel.sql(SELECTS)).reorder(order).limit(per_page).offset((page - 1) * per_page).to_a
    Page.new(runs, { page: page, per_page: per_page, total: total, total_pages: pages }, @scope.count, sort, dir.downcase)
  end

  private
    def base
      @scope.joins(JOINS)
    end

    def filter(rel)
      p = @params
      rel = rel.where(experiments_runs: { state: p[:state] }) if p[:state].present?
      rel = rel.where(experiments_runs: { condition: p[:condition] }) if p[:condition].present?
      rel = rel.where(experiments_runs: { request_index: p[:request_index].to_i }) if p[:request_index].present?
      rel = rel.where("la.state = ?", p[:attempt]) if p[:attempt].present?
      rel = rel.where("lr.measurement_class = ?", p[:measurement_class]) if p[:measurement_class].present?
      if p[:outcome] == "none"
        rel = rel.where("lr.id IS NULL")
      elsif p[:outcome].present?
        rel = rel.where("lr.measurement_outcome = ?", p[:outcome])
      end
      rel = rel.where("experiments_runs.created_at >= ?", time(p[:started_from])) if p[:started_from].present?
      rel = rel.where("experiments_runs.created_at < ?", time(p[:started_to])) if p[:started_to].present?
      rel
    end

    def time(value)
      Time.iso8601(value.to_s)
    rescue ArgumentError
      raise ArgumentError, "started_from / started_to must be ISO 8601 timestamps"
    end
end
