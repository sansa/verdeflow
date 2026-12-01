# Derives the measurement spec (for MeasureRunner / the Python CLI) from an
# accepted manifest's declared instrument and method window.
module ManifestSpec
  SOURCES = { "rapl" => "rapl", "utilization_tdp" => "utilization_tdp", "cpu_estimate" => "utilization_tdp",
              "codecarbon" => "codecarbon" }.freeze
  DEFAULT_WINDOW_S = 5

  def self.for(manifest, run:, attempt:)
    content = manifest.content || {}
    instrument = content.dig("measurement", "instruments", 0) || {}
    {
      source: SOURCES.fetch(instrument["kind"], "simulated"),
      window_s: content.dig("method", "measurement_window_s") || DEFAULT_WINDOW_S,
      sample_rate_hz: 5,
      run_id: run.public_id,
      attempt_id: attempt.public_id,
      channel_ref: instrument["resource_id"],
      config: instrument["config"] || {}
    }.compact
  end
end
