# Builds a manifest's raw-data export: a ZIP with the manifest, a one-row-per-run
# CSV summary, and per run its result documents plus the retained evidence
# (canonical and native samples). Evidence is included only when its stored
# bytes still match the sealed digest; otherwise the run is marked so the gap is
# explicit rather than silently filled.
require "csv"
require "zip"

class ManifestExport
  FORMAT_VERSION = "1".freeze
  CSV_COLUMNS = %w[
    run_number run_id run_state attempt_state started_at
    measurement_outcome measurement_class observable boundary
    gross_energy_j mean_power_w coverage_known coverage_fraction window_s
    analysis_method analysis_version result_sha256
    canonical_samples native_samples
    condition series_id series_name series_label series_position request_index request_name baseline_run_id
    load_requests load_ok load_errors load_rps latency_p50_ms latency_p95_ms latency_p99_ms
    baseline_mean_power_w net_power_w net_energy_j net_mj_per_request
  ].freeze

  # Evidence status per artifact kind, as written to runs.csv.
  RETAINED = "retained".freeze
  NOT_RETAINED = "not_retained".freeze
  NO_ARTIFACT = "none".freeze
  INTEGRITY_MISMATCH = "integrity_mismatch".freeze

  def initialize(manifest, exported_at: Time.current)
    @manifest = manifest
    @exported_at = exported_at
  end

  def filename
    slug = @manifest.plan.title.parameterize.presence || "plan"
    "verdeflow-#{slug}-manifest-#{@manifest.revision}.zip"
  end

  # Returns the ZIP bytes.
  def build
    runs = @manifest.runs.order(:repetition_index).includes(:attempts, :results, :artifacts, :series, :manifest).to_a
    @metrics = RunMetrics.for(runs)
    rows = []
    buffer = Zip::OutputStream.write_buffer do |zip|
      put(zip, "README.txt", readme)
      put(zip, "manifest.json", JSON.pretty_generate(manifest_document))
      runs.each { |run| rows << export_run(zip, run) }
      put(zip, "runs.csv", runs_csv(rows))
    end
    buffer.string
  end

  private
    def export_run(zip, run)
      dir = "runs/run-#{run.repetition_index.to_s.rjust(3, '0')}-#{run.public_id[0, 8]}"
      results = run.results.sort_by(&:created_at)
      results.each do |result|
        put(zip, "#{dir}/result-#{result.analysis_method}@#{result.analysis_version}.json",
          JSON.pretty_generate(result.document))
      end

      evidence = {}
      [ MeasurementEvidence::CANONICAL_KIND, MeasurementEvidence::NATIVE_KIND ].each do |kind|
        artifact = run.artifacts.select { |a| a.kind == kind && a.sealed? }.max_by(&:created_at)
        evidence[kind] = evidence_status(artifact)
        put(zip, "#{dir}/#{kind}.json", EvidenceStore.read(artifact.storage_key)) if evidence[kind] == RETAINED
      end

      csv_row(run, results.last, evidence)
    end

    def evidence_status(artifact)
      return NO_ARTIFACT if artifact.nil?

      bytes = EvidenceStore.read(artifact.storage_key)
      return NOT_RETAINED if bytes.nil?
      return INTEGRITY_MISMATCH unless Digest::SHA256.hexdigest(bytes) == artifact.sha256

      RETAINED
    end

    def csv_row(run, result, evidence)
      doc = result&.document || {}
      coverage = doc["coverage"] || {}
      window = doc.dig("window", "duration_s") || window_s
      energy = result&.gross_energy_j
      {
        "run_number" => run.repetition_index, "run_id" => run.public_id, "run_state" => run.state,
        "attempt_state" => run.attempts.max_by(&:sequence)&.state, "started_at" => run.created_at.utc.iso8601,
        "measurement_outcome" => result&.measurement_outcome, "measurement_class" => result&.measurement_class,
        "observable" => result&.observable, "boundary" => result&.boundary,
        "gross_energy_j" => energy, "mean_power_w" => (energy && window.to_f.positive? ? energy / window.to_f : nil),
        "coverage_known" => coverage["known"], "coverage_fraction" => coverage["fraction"], "window_s" => window,
        "analysis_method" => result&.analysis_method, "analysis_version" => result&.analysis_version,
        "result_sha256" => result&.content_sha256,
        "canonical_samples" => evidence[MeasurementEvidence::CANONICAL_KIND],
        "native_samples" => evidence[MeasurementEvidence::NATIVE_KIND]
      }.merge(comparison_columns(@metrics[run.id] || {}))
    end

    # Series, load, and net columns (#26); blank when not applicable.
    def comparison_columns(m)
      load = m[:load] || {}
      latency = load["latency_ms"] || {}
      {
        "condition" => m[:condition], "series_id" => m[:series_id], "series_name" => m[:series_name],
        "series_label" => m[:series_label], "series_position" => m[:series_position],
        "request_index" => m[:request_index], "request_name" => m[:request_name],
        "baseline_run_id" => m[:baseline_run_id],
        "load_requests" => load["requests"], "load_ok" => load["ok"],
        "load_errors" => (load["http_errors"].to_i + load["transport_errors"].to_i if load["requests"]),
        "load_rps" => load["rps"], "latency_p50_ms" => latency["p50"], "latency_p95_ms" => latency["p95"],
        "latency_p99_ms" => latency["p99"],
        "baseline_mean_power_w" => m[:baseline_mean_power_w], "net_power_w" => m[:net_power_w],
        "net_energy_j" => m[:net_energy_j], "net_mj_per_request" => m[:net_mj_per_request]
      }
    end

    def runs_csv(rows)
      CSV.generate do |csv|
        csv << CSV_COLUMNS
        rows.each { |row| csv << CSV_COLUMNS.map { |column| row[column] } }
      end
    end

    def window_s
      @manifest.content&.dig("method", "measurement_window_s")
    end

    def manifest_document
      { export_format_version: FORMAT_VERSION, exported_at: @exported_at.utc.iso8601,
        plan: { id: @manifest.plan.public_id, title: @manifest.plan.title },
        manifest: { id: @manifest.id, revision: @manifest.revision, state: @manifest.state,
          schema_version: @manifest.schema_version, canonicalization: @manifest.canonicalization,
          content_sha256: @manifest.content_sha256, accepted_at: @manifest.accepted_at&.utc&.iso8601,
          content: @manifest.content } }
    end

    def readme
      <<~TEXT
        VerdeFlow manifest export (format #{FORMAT_VERSION})
        Plan: #{@manifest.plan.title}
        Manifest: revision #{@manifest.revision} (sha256 #{@manifest.content_sha256})
        Exported: #{@exported_at.utc.iso8601}

        manifest.json   the manifest as accepted, with its plan
        runs.csv        one row per run: states, outcome, class, gross energy (J),
                        mean power (W), coverage, window, analysis version, and
                        the evidence status of its samples; for load series also
                        the condition (load / baseline), its baseline run, the
                        load applied (requests, errors, req/s, latency p50/p95/p99),
                        and net power, net energy, and net energy per request
                        (loaded minus baseline power, over the loaded window)
        runs/<run>/     per run: result-<method>@<version>.json (every analysis
                        version), canonical_samples.json, native_samples.json

        Evidence status (runs.csv canonical_samples / native_samples):
          retained            file included; its SHA-256 matches the sealed digest
          not_retained        sealed, but the bytes were not stored (runs from
                              before evidence storage); only the digest exists
          integrity_mismatch  stored bytes no longer match the sealed digest;
                              not included
          none                no such artifact for the run

        measurement_class "software_estimated" or "simulated" is not a
        commissioned physical measurement. Partial and failed outcomes cover less
        than the intended window; do not average them with valid runs.
      TEXT
    end

    def put(zip, name, content)
      zip.put_next_entry(name)
      zip.write(content)
    end
end
