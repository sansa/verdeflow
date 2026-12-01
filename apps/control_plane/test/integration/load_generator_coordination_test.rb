require "test_helper"

# A load generator in a coordinated attempt (#13/#36): it starts only once the
# target is running, the target cannot stop while load is still applied, and the
# load period (the load generator's own start/stop) defines the measured window.
#
# Clocks: the target runs 2.0 s behind the control plane, the load generator
# 1.0 s ahead, the collector 0.5 s ahead.
class LoadGeneratorCoordinationTest < ActionDispatch::IntegrationTest
  include ActiveSupport::Testing::TimeHelpers

  CAPABILITY = {
    "measurement_class" => "hardware_measured", "observable" => "raw_current_voltage", "boundary" => "dc_rail",
    "clock" => { "source" => "host_utc", "alignable" => true },
    "channels" => [ { "id" => "ch_i", "quantity" => "current", "unit" => "A" }, { "id" => "ch_v", "quantity" => "voltage", "unit" => "V" } ]
  }.freeze
  CHANNEL = "reg:channel/lg-dc".freeze
  MACHINES = { "target" => "reg:host/lg-target", "collector" => "reg:host/lg-collector",
               "load_generator" => "reg:host/lg-loadgen" }.freeze
  OFFSETS = { "target" => -2.0, "collector" => 0.5, "load_generator" => 1.0 }.freeze

  setup do
    travel_to Time.utc(2026, 12, 1, 12, 0, 0)
    researcher = User.create!(email_address: "lg@example.test", password: "a-very-long-secret")
    @project = Project.create!(name: "Load lab")
    Membership.create!(user: researcher, project: @project, role: "researcher")
    _, @write = PersonalAccessToken.issue!(user: researcher, project: @project, name: "CLI",
      scopes: %w[experiments:read experiments:write], expires_at: 1.day.from_now)
    host = Resources::Host.create!(resource_id: MACHINES["collector"], role: "collector", state: "available")
    instrument = Resources::Instrument.create!(resource_id: "reg:instrument/lg-ina260", host: host, model: "INA260")
    channel = Resources::Channel.create!(resource_id: CHANNEL, instrument: instrument, capability: CAPABILITY)
    channel.transition_to!(:commissioning)
    channel.transition_to!(:available)
    manifest = Experiments::Plan.create!(project: @project, title: "Plan", created_by_id: researcher.id)
      .manifests.create!(revision: 1, schema_version: "0.1.0", content: {
        "method" => { "measurement_window_s" => 10 },
        "measurement" => { "instruments" => [ { "kind" => "ina260", "resource_id" => CHANNEL, "config" => {} } ] },
        "resources" => { "collector_host" => MACHINES["collector"], "target" => MACHINES["target"],
                         "load_generator" => MACHINES["load_generator"] } })
    manifest.accept!
    post api_project_manifest_runs_path(@project.public_id, manifest.id), headers: { "Authorization" => "Bearer #{@write}" }, as: :json
    @run_id = body.dig("run", "public_id")
    @attempt_id = body.dig("attempt", "public_id")
    @secrets = body["grants"].to_h { |g| [ g["role"], g["secret"] ] }
  end

  teardown { travel_back }

  def body = JSON.parse(response.body)
  def attempt = Experiments::Attempt.find_by!(public_id: @attempt_id)
  def source_now(role) = (Time.current + OFFSETS[role]).utc.iso8601(6)

  def report(role, operation, command_id: nil, detail: nil)
    post api_agent_attempt_events_path(@attempt_id),
      params: { machine_identity: MACHINES[role], operation: operation, source_utc: source_now(role), rtt_s: 0.004,
                command_id: command_id, detail: detail }.compact,
      headers: { "Authorization" => "Bearer #{@secrets[role]}" }, as: :json
  end

  def upload(t0_utc)
    samples = (0..30).flat_map { |i| [
      { "t" => i * 0.5, "channel" => "ch_i", "quantity" => "current", "value" => 0.8, "unit" => "A", "quality" => "ok" },
      { "t" => i * 0.5, "channel" => "ch_v", "quantity" => "voltage", "value" => 5.0, "unit" => "V", "quality" => "ok" } ] }
    canonical = { "schema_version" => "0.1.0", "samples" => samples,
      "stream" => CAPABILITY.merge("t0_utc" => t0_utc, "source" => { "adapter" => "ina260", "adapter_version" => "1.0.0", "channel_ref" => CHANNEL }) }
    post api_agent_attempt_measurements_path(@attempt_id),
      params: { machine_identity: MACHINES["collector"], measurement: { "canonical_samples" => canonical,
                                                                        "acquisition" => { "outcome" => "success", "flags" => [] } } },
      headers: { "Authorization" => "Bearer #{@secrets['collector']}" }, as: :json
  end

  def with_analysis
    calls = []
    original = AnalysisRunner.method(:run)
    AnalysisRunner.singleton_class.send(:define_method, :run) do |_bytes, **kw|
      calls << kw
      outcome = { "success" => "valid", "partial" => "partial", "failed" => "failed" }[kw.dig(:acquisition, "outcome") || "success"]
      { "schema_version" => "0.1.0", "measurement_outcome" => outcome, "measurement_class" => "hardware_measured",
        "observable" => "raw_current_voltage", "boundary" => "dc_rail", "gross_energy_j" => 20.0,
        "coverage" => { "known" => true, "fraction" => 1.0 },
        "provenance" => { "analysis_method" => "energy-v0.1", "analysis_version" => "0.3.0" } }
    end
    yield calls
  ensure
    AnalysisRunner.singleton_class.send(:define_method, :run, original)
  end

  def all_prepared_and_acquiring!
    %w[target collector load_generator].each { |role| report(role, "prepare") }
    travel 1.second
    @collector_t0 = source_now("collector")
    report("collector", "start")
  end

  test "the load generator waits for the target, and the target waits for the load to end" do
    all_prepared_and_acquiring!
    report("load_generator", "start")
    assert_response :conflict
    assert_equal "target_not_running", body["error"]

    report("target", "start")
    report("load_generator", "start")
    assert_response :success

    report("target", "stop")
    assert_response :conflict
    assert_equal "load_still_applied", body["error"]

    report("load_generator", "stop")
    report("target", "stop")
    assert_response :success
  end

  test "the load period defines the window, and the attempt concludes when all three complete" do
    all_prepared_and_acquiring!
    travel 1.second
    report("target", "start")      # server T0+2 s
    travel 1.second
    report("load_generator", "start") # server T0+3 s
    travel 6.seconds
    report("load_generator", "stop")  # server T0+9 s
    report("load_generator", "complete")
    assert_response :success
    travel 1.second
    report("target", "stop")
    report("target", "complete")
    assert_equal "running", attempt.state, "the collector has not finished"

    with_analysis do |calls|
      upload(@collector_t0)
      assert_response :created
      # The collector's stream started at server T0+1 s: the load period lies at 2.0-8.0 s on it.
      assert_equal [ 2.0, 8.0 ], calls.sole[:window_offsets]
    end
    assert_equal "succeeded", attempt.state

    get coordination_api_project_run_path(@project.public_id, @run_id), headers: { "Authorization" => "Bearer #{@write}" }
    window = body["attempts"].sole["window"]
    assert_equal [ "load_generator", 6.0, true ], window.values_at("defined_by", "duration_s", "complete")
  end

  test "the load generator's load summary is recorded and shown with the coordination" do
    all_prepared_and_acquiring!
    report("target", "start")
    report("load_generator", "start")
    report("load_generator", "stop")
    summary = { "kind" => "http_load", "requests" => 1200, "ok" => 1200, "rps" => 200.0,
                "latency_ms" => { "p50" => 3.1, "p95" => 9.4 } }
    report("load_generator", "complete", detail: summary)
    assert_response :success

    get coordination_api_project_run_path(@project.public_id, @run_id), headers: { "Authorization" => "Bearer #{@write}" }
    attempt_summary = body["attempts"].sole
    assert_equal summary, attempt_summary["load"]
    assert_equal summary, attempt_summary["events"].find { |e| e["operation"] == "complete" }["detail"]
  end

  test "a detail that is not an object, or too large, is refused and records nothing" do
    all_prepared_and_acquiring!
    report("target", "start")
    assert_no_difference -> { Experiments::ParticipantEvent.count } do
      report("target", "heartbeat", command_id: "t:hb:1", detail: { "blob" => "x" * 5000 })
    end
    assert_response :unprocessable_entity
    assert_match(/detail exceeds/, body["detail"])
  end

  test "a load generator that never stops leaves the window incomplete" do
    all_prepared_and_acquiring!
    report("target", "start")
    report("load_generator", "start")
    travel 5.seconds
    with_analysis do |calls|
      upload(@collector_t0)
      assert_includes calls.sole.dig(:acquisition, "flags"), "window_incomplete"
      assert_equal "partial", calls.sole.dig(:acquisition, "outcome")
    end
  end

  test "a failed load generator fails the attempt and does not block the target" do
    all_prepared_and_acquiring!
    report("target", "start")
    report("load_generator", "start")
    report("load_generator", "fail")
    assert_equal "failed", attempt.state
    report("target", "stop")
    assert_equal "attempt_concluded", body["error"]
  end

  test "heartbeats are recorded, summarized, and refused once the attempt concluded" do
    all_prepared_and_acquiring!
    report("target", "start")
    report("target", "heartbeat", command_id: "target:heartbeat:1")
    report("target", "heartbeat", command_id: "target:heartbeat:2")
    assert_response :success
    report("target", "heartbeat", command_id: "target:heartbeat:2")
    assert body["duplicate"]

    get coordination_api_project_run_path(@project.public_id, @run_id), headers: { "Authorization" => "Bearer #{@write}" }
    summary = body["attempts"].sole
    assert_equal 2, summary["participants"].find { |p| p["role"] == "target" }["heartbeats"]
    assert_not summary["events"].any? { |e| e["operation"] == "heartbeat" }, "heartbeats are not listed"

    report("load_generator", "fail")
    report("target", "heartbeat", command_id: "target:heartbeat:3")
    assert_response :conflict
    assert_equal "attempt_concluded", body["error"]
  end
end
