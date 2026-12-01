require "test_helper"

# The coordination watchdog (#36): agent attempts whose participants go silent
# are failed, their grants revoked, the run concluded, and the channel either
# freed or, when cleanup is uncertain, quarantined for a lab operator.
class CoordinationWatchdogTest < ActionDispatch::IntegrationTest
  include ActiveSupport::Testing::TimeHelpers

  CAPABILITY = {
    "measurement_class" => "hardware_measured", "observable" => "raw_current_voltage", "boundary" => "dc_rail",
    "clock" => { "source" => "host_utc", "alignable" => true },
    "channels" => [ { "id" => "ch_i", "quantity" => "current", "unit" => "A" }, { "id" => "ch_v", "quantity" => "voltage", "unit" => "V" } ]
  }.freeze
  CHANNEL = "reg:channel/wd-dc".freeze
  COLLECTOR = "reg:host/wd-collector".freeze
  TARGET = "reg:host/wd-target".freeze
  WINDOW_S = 10 # deadline after the last report: 10 s window + 120 s grace

  setup do
    travel_to Time.utc(2026, 12, 1, 12, 0, 0)
    researcher = User.create!(email_address: "wd@example.test", password: "a-very-long-secret")
    @project = Project.create!(name: "Watchdog lab")
    Membership.create!(user: researcher, project: @project, role: "researcher")
    _, @write = PersonalAccessToken.issue!(user: researcher, project: @project, name: "CLI",
      scopes: %w[experiments:read experiments:write], expires_at: 1.day.from_now)
    host = Resources::Host.create!(resource_id: COLLECTOR, role: "collector", state: "available")
    instrument = Resources::Instrument.create!(resource_id: "reg:instrument/wd-ina260", host: host, model: "INA260")
    @channel = Resources::Channel.create!(resource_id: CHANNEL, instrument: instrument, capability: CAPABILITY)
    @channel.transition_to!(:commissioning)
    @channel.transition_to!(:available)
    @manifest = Experiments::Plan.create!(project: @project, title: "Plan", created_by_id: researcher.id)
      .manifests.create!(revision: 1, schema_version: "0.1.0", content: {
        "method" => { "measurement_window_s" => WINDOW_S },
        "measurement" => { "instruments" => [ { "kind" => "ina260", "resource_id" => CHANNEL, "config" => {} } ] },
        "resources" => { "collector_host" => COLLECTOR, "target" => TARGET } })
    @manifest.accept!
    start_run
  end

  teardown { travel_back }

  def body = JSON.parse(response.body)
  def attempt = Experiments::Attempt.find_by!(public_id: @attempt_id)
  def reservation = Resources::Reservation.find_by!(held_by: "run:#{@run_id}")

  def start_run
    post api_project_manifest_runs_path(@project.public_id, @manifest.id), headers: { "Authorization" => "Bearer #{@write}" }, as: :json
    assert_response :created
    @run_id = body.dig("run", "public_id")
    @attempt_id = body.dig("attempt", "public_id")
    @secrets = body["grants"].to_h { |g| [ g["role"], g["secret"] ] }
  end

  def report(role, operation, command_id: nil)
    machine = role == "target" ? TARGET : COLLECTOR
    post api_agent_attempt_events_path(@attempt_id),
      params: { machine_identity: machine, operation: operation, source_utc: Time.current.utc.iso8601(6), rtt_s: 0.003,
                command_id: command_id }.compact,
      headers: { "Authorization" => "Bearer #{@secrets[role]}" }, as: :json
  end

  def started!
    report("target", "prepare")
    report("collector", "prepare")
    report("collector", "start")
    report("target", "start")
    assert_equal "running", attempt.state
  end

  def control_event
    Experiments::ParticipantEvent.find_by!(attempt_id: attempt.id, role: "control")
  end

  test "a collector silent mid-acquisition fails the attempt and quarantines the channel" do
    started!
    travel (WINDOW_S + 119).seconds
    assert_empty CoordinationWatchdog.run!, "still within the window plus grace"

    travel 2.seconds
    outcomes = CoordinationWatchdog.run!
    assert_equal [ "participant_silent" ], outcomes.map { |o| o["reason"] }
    assert_equal "failed", attempt.state
    assert_equal "failed", attempt.run.state
    assert_equal "quarantined", reservation.state
    assert_equal "quarantined", @channel.reload.state, "cleanup is uncertain: the collector never finalized"
    assert_equal({ "reason" => "participant_silent", "silent" => %w[target collector], "quarantined" => [ CHANNEL ] },
      control_event.payload)
    assert Resources::AttemptGrant.where(attempt_ref: @attempt_id).all? { |g| g.state == "revoked" }
    assert AuditEvent.exists?(action: "watchdog:fail")

    report("collector", "collect")
    assert_response :forbidden, "the silent agent's grant is revoked"
    assert_empty CoordinationWatchdog.run!, "idempotent"
  end

  test "participants that keep sending heartbeats stay alive past the heartbeat timeout" do
    started!
    @beat = 0
    6.times do
      travel 10.seconds
      %w[target collector].each { |role| report(role, "heartbeat", command_id: "#{role}:heartbeat:#{@beat += 1}") }
      assert_empty CoordinationWatchdog.run!
    end
    assert_equal "running", attempt.state
  end

  test "heartbeat_missed names only the participant that went quiet, long before window plus grace" do
    started!
    report("collector", "heartbeat", command_id: "collector:heartbeat:1")
    report("target", "heartbeat", command_id: "target:heartbeat:1")
    travel 20.seconds
    report("target", "heartbeat", command_id: "target:heartbeat:2")
    travel 11.seconds # collector last reported 31 s ago; target 11 s ago
    outcomes = CoordinationWatchdog.run!
    assert_equal [ "heartbeat_missed" ], outcomes.map { |o| o["reason"] }
    assert_equal %w[collector], control_event.payload["silent"]
    assert_equal "failed", attempt.state
    assert_equal "quarantined", @channel.reload.state, "the collector was acquiring and never finalized"
  end

  test "a participant without heartbeats is still judged by window plus grace" do
    started!
    report("target", "heartbeat", command_id: "target:heartbeat:1")
    travel 25.seconds
    report("target", "heartbeat", command_id: "target:heartbeat:2")
    travel 25.seconds # the collector sent no heartbeats: 50 s of silence is within 10 s + 120 s
    assert_empty CoordinationWatchdog.run!
  end

  test "a target silent after the collector finished frees the channel" do
    started!
    Experiments::ParticipantEvent.create!(attempt_id: attempt.id, role: "collector", machine_identity: COLLECTOR,
      operation: "finalize", received_at: Time.current)
    travel (WINDOW_S + 121).seconds
    CoordinationWatchdog.run!
    assert_equal "failed", attempt.state
    assert_equal "released", reservation.state
    assert_equal "available", @channel.reload.state
    assert_equal %w[target], control_event.payload["silent"]
  end

  test "an attempt nobody starts fails after the ready timeout and frees the channel" do
    report("target", "prepare")
    travel 599.seconds
    assert_empty CoordinationWatchdog.run!
    travel 2.seconds
    assert_equal [ "participants_never_started" ], CoordinationWatchdog.run!.map { |o| o["reason"] }
    assert_equal "failed", attempt.state
    assert_equal "available", @channel.reload.state
    assert_equal "released", reservation.state
  end

  test "an expired lease fails the attempt and quarantines the channel" do
    started!
    reservation.current_lease.update_column(:expires_at, 1.second.ago)
    assert_equal [ "lease_expired" ], CoordinationWatchdog.run!.map { |o| o["reason"] }
    assert_equal "failed", attempt.state
    assert_equal "quarantined", @channel.reload.state
    assert_equal "expired", Resources::Lease.where(reservation_id: reservation.id).order(:id).last.state
  end

  test "an operator recovers a quarantined channel and it can be reserved again" do
    started!
    travel (WINDOW_S + 121).seconds
    CoordinationWatchdog.run!
    assert_equal "quarantined", @channel.reload.state

    @channel.transition_to!(:maintenance)
    @channel.transition_to!(:available)
    start_run # the released claims no longer block the channel
    assert_equal "pending", attempt.state
  end

  test "one-click runs without agent grants are left alone" do
    Resources::Reservation.where(held_by: "run:#{@run_id}").find_each(&:release!)
    manifest = Experiments::Plan.create!(project: @project, title: "One click")
      .manifests.create!(revision: 1, schema_version: "0.1.0", content: { "method" => { "measurement_window_s" => 5 } })
    manifest.accept!
    one_click = manifest.start_repetition!(index: 1).start_attempt!
    one_click.transition_to!(:running)
    travel 1.day
    CoordinationWatchdog.run!
    assert_equal "running", one_click.reload.state
  end

  test "the watchdog job is scheduled" do
    schedule = YAML.load_file(Rails.root.join("config/recurring.yml"))
    %w[development production].each do |env|
      assert_equal "CoordinationWatchdogJob", schedule.dig(env, "coordination_watchdog", "class")
    end
  end

  test "a cleanly concluded run's lease is never mistaken for uncertain cleanup" do
    started!
    Experiments::ParticipantEvent.create!(attempt_id: attempt.id, role: "collector", machine_identity: COLLECTOR,
      operation: "finalize", received_at: Time.current)
    report("target", "stop")
    report("target", "complete")
    assert_equal "succeeded", attempt.state
    assert_equal "released", reservation.state

    travel 2.hours # long past the lease expiry
    assert_empty CoordinationWatchdog.run!
    assert_equal "available", @channel.reload.state, "a clean run's channel is never quarantined"
    lease = Resources::Lease.where(reservation_id: reservation.id).sole
    assert_equal [ "expired", "released" ], [ lease.state, lease.recovery_outcome ]
  end

  test "a released reservation with a lease left active (older data) is closed, not quarantined" do
    report("target", "prepare")
    reservation.update_columns(state: "released") # as runs concluded before leases ended with release
    reservation.claims.update_all(released_at: Time.current)
    attempt.update_columns(state: "failed", finished_at: Time.current)
    travel 2.hours
    CoordinationWatchdog.run!
    assert_equal "available", @channel.reload.state
    assert_equal "released", Resources::Lease.where(reservation_id: reservation.id).sole.recovery_outcome
  end
end
