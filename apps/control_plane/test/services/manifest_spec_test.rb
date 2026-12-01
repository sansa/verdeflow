require "test_helper"

class ManifestSpecTest < ActiveSupport::TestCase
  CAPABILITY = {
    "measurement_class" => "hardware_measured", "observable" => "raw_current_voltage", "boundary" => "dc_rail",
    "clock" => { "source" => "host_utc", "alignable" => true },
    "channels" => [ { "id" => "ch_i", "quantity" => "current", "unit" => "A" }, { "id" => "ch_v", "quantity" => "voltage", "unit" => "V" } ]
  }.freeze

  setup do
    host = Resources::Host.create!(resource_id: "reg:host/pi5-collector", role: "collector", state: "available")
    instrument = Resources::Instrument.create!(resource_id: "reg:instrument/ina260-pi5", host: host, model: "INA260",
      driver: "ina260", connection: { "i2c_bus" => 1, "address" => 0x40 },
      calibration: { "status" => "calibrated", "reference" => "bench DMM 2026-12", "accuracy_class" => "0.5%" })
    Resources::Channel.create!(resource_id: "reg:channel/pi5-dc-main", instrument: instrument, capability: CAPABILITY)
    @project = Project.create!(name: "Spec lab")
  end

  def spec_for(instrument)
    manifest = Experiments::Plan.create!(project: @project, title: "Plan").manifests.create!(revision: 1, schema_version: "0.1.0",
      content: { "method" => { "measurement_window_s" => 30 }, "measurement" => { "instruments" => [ instrument ] } })
    manifest.accept!
    run = manifest.start_repetition!(index: 1)
    ManifestSpec.for(manifest, run: run, attempt: run.start_attempt!)
  end

  test "an INA260 spec carries the commissioned connection, calibration, and instrument" do
    spec = spec_for({ "kind" => "ina260", "schema_version" => "1.0.0", "resource_id" => "reg:channel/pi5-dc-main",
      "config" => { "sample_rate_hz" => 100, "averaging" => 4 } })
    assert_equal "ina260", spec[:source]
    assert_equal 30, spec[:window_s]
    assert_equal 100, spec[:sample_rate_hz]
    assert_equal "reg:channel/pi5-dc-main", spec[:channel_ref]
    assert_equal({ "i2c_bus" => 1, "address" => 64 }, spec[:config]["device"])
    assert_equal "calibrated", spec[:config].dig("calibration", "status")
    assert_equal "reg:instrument/ina260-pi5", spec[:config]["instrument_ref"]
    assert_equal 4, spec[:config]["averaging"]
  end

  test "a manifest cannot supply commissioning facts" do
    spec = spec_for({ "kind" => "ina260", "schema_version" => "1.0.0", "resource_id" => "reg:channel/pi5-dc-main",
      "config" => { "sample_rate_hz" => 10, "device" => { "i2c_bus" => 0, "address" => 0x45 },
                    "calibration" => { "status" => "calibrated", "accuracy_class" => "0.001%" } } })
    assert_equal({ "i2c_bus" => 1, "address" => 64 }, spec[:config]["device"])
    assert_equal "0.5%", spec[:config].dig("calibration", "accuracy_class")
  end

  test "an instrument without a commissioned channel gets no device" do
    spec = spec_for({ "kind" => "rapl", "config" => { "zone_path" => "/sys/class/powercap/intel-rapl:0" } })
    assert_equal "rapl", spec[:source]
    assert_equal 5, spec[:sample_rate_hz]
    assert_nil spec[:config]["device"]
  end
end
