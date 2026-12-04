require "test_helper"

# Cross-host coordination (#13/#36): a target and a collector on separate hosts
# acknowledge the same attempt, start in order, and the target's own start/stop
# timestamps define the measured window, which is mapped onto the collector's
# clock for analysis. Incomplete coordination can never yield a valid result.
#
# Clocks in these tests: the target runs 2.0 s behind the control plane and the
# collector 0.5 s ahead; the control-plane clock is frozen with travel_to.
class CoordinationTest < ActionDispatch::IntegrationTest
  include ActiveSupport::Testing::TimeHelpers

  CAPABILITY = {
    "measurement_class" => "hardware_measured", "observable" => "raw_current_voltage", "boundary" => "dc_rail",
    "clock" => { "source" => "host_utc", "alignable" => true },
    "channels" => [ { "id" => "ch_i", "quantity" => "current", "unit" => "A" }, { "id" => "ch_v", "quantity" => "voltage", "unit" => "V" } ]
  }.freeze
  CHANNEL = "reg:channel/coord-dc".freeze
  COLLECTOR = "reg:host/coord-collector".freeze
  TARGET = "reg:host/coord-target".freeze
  T0 = Time.utc(2026, 12, 1, 12, 0, 0)
  OFFSETS = { "target" => -2.0, "collector" => 0.5 }.freeze # participant clock = server clock + offset

  setup do
    travel_to T0
    researcher = User.create!(email_address: "coord@example.test", password: "a-very-long-secret")
    @project = Project.create!(name: "Coordination lab")
    Membership.create!(user: researcher, project: @project, role: "researcher")
    _, @write = PersonalAccessToken.issue!(user: researcher, project: @project, name: "CLI",
      scopes: %w[experiments:read experiments:write], expires_at: 1.day.from_now)
    host = Resources::Host.create!(resource_id: COLLECTOR, role: "collector", state: "available")
    instrument = Resources::Instrument.create!(resource_id: "reg:instrument/coord-ina260", host: host, model: "INA260")
    channel = Resources::Channel.create!(resource_id: CHANNEL, instrument: instrument, capability: CAPABILITY)
    channel.transition_to!(:commissioning)
    channel.transition_to!(:available)

    manifest = Experiments::Plan.create!(project: @project, title: "Plan", created_by_id: researcher.id)
      .manifests.create!(revision: 1, schema_version: "0.1.0", content: {
        "method" => { "measurement_window_s" => 10 },
        "measurement" => { "instruments" => [ { "kind" => "ina260", "resource_id" => CHANNEL, "config" => {} } ] },
        "resources" => { "collector_host" => COLLECTOR, "target" => TARGET } })
    manifest.accept!
    post api_project_manifest_runs_path(@project.public_id, manifest.id), headers: { "Authorization" => "Bearer #{@write}" }, as: :json
    @run_id = body.dig("run", "public_id")
    @attempt_id = body.dig("attempt", "public_id")
    @secrets = body["grants"].to_h { |g| [ g["role"], g["secret"] ] }
    @machines = { "target" => TARGET, "collector" => COLLECTOR }
  end

  teardown { travel_back }

  def body = JSON.parse(response.body)
  def attempt = Experiments::Attempt.find_by!(public_id: @attempt_id)
  def the_run = Experiments::Run.find_by!(public_id: @run_id)

  # The participant's own clock reading for "now".
  def source_now(role) = (Time.current + OFFSETS[role]).utc.iso8601(6)

  def report(role, operation, rtt_s: 0.004, command_id: nil, source_utc: source_now(role))
    params = { machine_identity: @machines[role], operation: operation, source_utc: source_utc, rtt_s: rtt_s,
               command_id: command_id }.compact
    post api_agent_attempt_events_path(@attempt_id), params: params,
      headers: { "Authorization" => "Bearer #{@secrets[role]}" }, as: :json
  end

  def canonical(t0_utc)
    { "schema_version" => "0.1.0",
      "stream" => CAPABILITY.merge("t0_utc" => t0_utc, "source" => { "adapter" => "ina260", "adapter_version" => "1.0.0",
                                                                     "channel_ref" => CHANNEL }),
      "samples" => (0..20).flat_map { |i| [
        { "t" => i * 0.5, "channel" => "ch_i", "quantity" => "current", "value" => 0.8, "unit" => "A", "quality" => "ok" },
        { "t" => i * 0.5, "channel" => "ch_v", "quantity" => "voltage", "value" => 5.0, "unit" => "V", "quality" => "ok" } ] } }
  end

  def upload(t0_utc)
    post api_agent_attempt_measurements_path(@attempt_id),
      params: { machine_identity: COLLECTOR, measurement: { "canonical_samples" => canonical(t0_utc),
                                                            "acquisition" => { "outcome" => "success", "flags" => [] } } },
      headers: { "Authorization" => "Bearer #{@secrets['collector']}" }, as: :json
  end

  def with_analysis
    calls = []
    original = AnalysisRunner.method(:run)
    AnalysisRunner.singleton_class.send(:define_method, :run) do |bytes, **kw|
      calls << kw
      outcome = { "success" => "valid", "partial" => "partial", "failed" => "failed" }[kw.dig(:acquisition, "outcome") || "success"]
      { "schema_version" => "0.1.0", "measurement_outcome" => outcome, "measurement_class" => "hardware_measured",
        "observable" => "raw_current_voltage", "boundary" => "dc_rail", "gross_energy_j" => outcome == "failed" ? nil : 20.0,
        "coverage" => { "known" => true, "fraction" => 1.0 },
        "provenance" => { "analysis_method" => "energy-v0.1", "analysis_version" => "0.3.0" } }
    end
    yield calls
  ensure
    AnalysisRunner.singleton_class.send(:define_method, :run, original)
  end

  # Acknowledge, start the collector, then run the target's workload for 5 s.
  def coordinated_window!
    report("target", "prepare")
    report("collector", "prepare", rtt_s: 0.002)
    travel 1.second
    @collector_t0 = source_now("collector") # the collector's stream origin, on its own clock
    report("collector", "start")
    travel 1.second
    report("target", "start")
    assert_response :success
    travel 5.seconds
    report("target", "stop")
    assert_response :success
  end

  test "no participant starts until every participant has acknowledged" do
    report("target", "prepare")
    report("collector", "start")
    assert_response :conflict
    assert_equal "participants_not_ready", body["error"]
    assert_equal [ "collector" ], body["missing"]
    assert_equal "pending", attempt.state
  end

  test "the target cannot start its workload before the collector is acquiring" do
    report("target", "prepare")
    report("collector", "prepare")
    report("target", "start")
    assert_response :conflict
    assert_equal "collector_not_acquiring", body["error"]
    report("collector", "start")
    report("target", "start")
    assert_response :success
  end

  test "a coordinated run records clocks and window, maps the window onto the collector, and concludes when all complete" do
    coordinated_window!
    report("target", "complete")
    assert_response :success
    assert_equal "running", attempt.state, "the collector has not finished yet"

    with_analysis do |calls|
      travel 1.second
      upload(@collector_t0)
      assert_response :created
      kw = calls.sole
      # Window: target start at server T0+2 s and stop at T0+7 s; the collector's stream started at
      # server T0+1 s, so the window lies at 1.0-6.0 s on the collector's stream.
      assert_equal [ 1.0, 6.0 ], kw[:window_offsets]
      assert_in_delta 5.0, kw[:window_s], 1e-6
      assert_nil kw[:acquisition]&.dig("flags")&.find { |f| f != "missing_samples" }, "clean coordination adds no flags"
    end
    assert_equal "succeeded", attempt.state
    assert_equal "finished", the_run.state
    assert_equal "released", Resources::Reservation.find_by!(held_by: "run:#{@run_id}").state

    get coordination_api_project_run_path(@project.public_id, @run_id), headers: { "Authorization" => "Bearer #{@write}" }
    summary = body["attempts"].sole
    clocks = summary["participants"].to_h { |p| [ p["role"], p["clock"] ] }
    assert_in_delta 2.0, clocks["target"]["offset_s"], 1e-6
    assert_in_delta(-0.5, clocks["collector"]["offset_s"], 1e-6)
    assert_in_delta 0.004, clocks["target"]["uncertainty_s"], 1e-9
    assert_equal({ "start_utc" => "2026-12-01T12:00:02.000000Z", "stop_utc" => "2026-12-01T12:00:07.000000Z",
                   "duration_s" => 5.0, "uncertainty_s" => 0.004, "defined_by" => "target", "complete" => true },
                 summary["window"])
    assert summary["participants"].all? { |p| p["acknowledged"] && p["completed"] }
  end

  test "a duplicate command changes nothing" do
    report("target", "prepare", command_id: "t-1")
    report("target", "prepare", command_id: "t-1")
    assert_response :success
    assert body["duplicate"]
    assert_equal 1, Experiments::ParticipantEvent.where(attempt_id: attempt.id, role: "target").count
  end

  test "stop before start is refused" do
    report("target", "prepare")
    report("collector", "prepare")
    report("target", "stop")
    assert_response :unprocessable_entity
    assert_equal "stop_before_start", body["error"]
  end

  test "a collector that finishes before the window closes gives at most a partial result" do
    report("target", "prepare")
    report("collector", "prepare")
    report("collector", "start")
    report("target", "start")
    with_analysis do |calls|
      upload(source_now("collector"))
      assert_response :created
      assert_equal "partial", calls.sole[:acquisition]["outcome"]
      assert_includes calls.sole[:acquisition]["flags"], "window_incomplete"
    end
    assert_equal "partial", Experiments::Result.find_by!(attempt_id: attempt.id).measurement_outcome
    assert_equal "running", attempt.state, "the target has not completed"
  end

  test "an unbounded clock relation gives at most a partial result" do
    report("target", "prepare", rtt_s: nil)
    report("collector", "prepare", rtt_s: nil)
    travel 1.second
    t0 = source_now("collector")
    report("collector", "start", rtt_s: nil)
    report("target", "start", rtt_s: nil)
    travel 2.seconds
    report("target", "stop", rtt_s: nil)
    with_analysis do |calls|
      upload(t0)
      assert_equal "partial", calls.sole[:acquisition]["outcome"]
      assert_includes calls.sole[:acquisition]["flags"], "clock_unaligned"
    end
  end

  test "a failing participant fails the attempt and frees the channel; late reports change nothing" do
    coordinated_window!
    report("target", "fail")
    assert_response :success
    assert_equal "failed", attempt.state
    assert_equal "failed", the_run.state
    assert_equal "released", Resources::Reservation.find_by!(held_by: "run:#{@run_id}").state

    upload(@collector_t0)
    assert_response :unprocessable_entity
    assert_equal "attempt_not_running", body["error"]
    report("collector", "stop")
    assert_response :conflict
    assert_equal "attempt_concluded", body["error"]
    assert_equal 0, Experiments::Result.where(attempt_id: attempt.id).count
  end

  test "a participant's failure reason is kept and shown in the coordination summary" do
    coordinated_window!
    post api_agent_attempt_events_path(@attempt_id),
      params: { machine_identity: @machines["collector"], operation: "fail", source_utc: source_now("collector"),
                detail: { "error" => "powerjoular measurement failed: GLIBC_2.38 not found" } },
      headers: { "Authorization" => "Bearer #{@secrets["collector"]}" }, as: :json
    assert_response :success
    summary = Coordination.new(attempt).summary
    collector = summary["participants"].find { |p| p["role"] == "collector" }
    assert collector["failed"]
    assert_equal "powerjoular measurement failed: GLIBC_2.38 not found", collector["error"]
    assert_nil summary["participants"].find { |p| p["role"] == "target" }["error"]
  end
end
