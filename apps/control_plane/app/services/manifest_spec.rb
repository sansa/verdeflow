# Derives the measurement spec (for MeasureRunner / the Python CLI and the agent's
# --measure mode) from an accepted manifest's declared instrument and window.
#
# Commissioning facts come from the instrument registry, never from the manifest:
# for a manifest instrument bound to a commissioned channel, the spec carries
# that channel's instrument connection (e.g. an INA260's I2C bus and address),
# its declared calibration, and its instrument reference. Any such keys in the
# manifest's own config are discarded.
module ManifestSpec
  SOURCES = { "rapl" => "rapl", "utilization_tdp" => "utilization_tdp", "cpu_estimate" => "utilization_tdp",
              "codecarbon" => "codecarbon", "ina260" => "ina260", "pi5_pmic" => "pi5_pmic",
              "powerjoular" => "powerjoular" }.freeze
  DEFAULT_WINDOW_S = 5
  DEFAULT_SAMPLE_RATE_HZ = 5
  COMMISSIONED_KEYS = %w[device calibration instrument_ref].freeze
  # Coordinated load runs: the collector starts first and must cover the other
  # agents starting, the load generator's warm-up, the load window, and stopping.
  ACQUISITION_SLACK_S = 15

  # How long the collector acquires. Normally the measurement window; with an
  # http_load workload the window is the load period, so the collector also
  # covers the warm-up and the coordination slack around it.
  # A series' prime run acquires for its own length (series_warmup_s).
  def self.acquisition_s(manifest, run: nil)
    content = manifest.content || {}
    window = (content.dig("method", "measurement_window_s") || DEFAULT_WINDOW_S).to_f
    return window unless LoadSpec.workload(manifest) && content.dig("resources", "load_generator").present?
    return content.dig("method", "series_warmup_s").to_f + ACQUISITION_SLACK_S if run&.condition == "prime"

    content.dig("method", "warmup_s").to_f + window + ACQUISITION_SLACK_S
  end

  def self.for(manifest, run:, attempt:)
    content = manifest.content || {}
    instrument = content.dig("measurement", "instruments", 0) || {}
    config = (instrument["config"] || {}).except(*COMMISSIONED_KEYS)
    {
      source: SOURCES.fetch(instrument["kind"], "simulated"),
      window_s: acquisition_s(manifest, run: run),
      sample_rate_hz: config["sample_rate_hz"] || DEFAULT_SAMPLE_RATE_HZ,
      run_id: run.public_id,
      attempt_id: attempt.public_id,
      channel_ref: instrument["resource_id"],
      config: config.merge(commissioned(instrument["resource_id"]))
    }.compact
  end

  def self.commissioned(channel_ref)
    return {} if channel_ref.blank?

    instrument = Resources::Channel.find_by(resource_id: channel_ref)&.instrument
    return {} if instrument.nil?

    { "device" => instrument.connection.presence, "calibration" => instrument.calibration.presence,
      "instrument_ref" => instrument.resource_id }.compact
  end
end
