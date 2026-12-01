require "test_helper"

class AgentEventsTest < ActionDispatch::IntegrationTest
  CAPABILITY = {
    "measurement_class" => "hardware_measured", "observable" => "power", "boundary" => "ac_wall",
    "clock" => { "source" => "ntp_disciplined", "alignable" => true },
    "channels" => [ { "id" => "ch_p", "quantity" => "power", "unit" => "W" } ]
  }.freeze
  CHANNEL = "reg:channel/otii-01-main".freeze
  TARGET = "reg:host/pi-01".freeze

  setup do
    @researcher = User.create!(email_address: "agentev-researcher@example.test", password: "a-very-long-secret")
    @project = Project.create!(name: "Agent events lab")
    Membership.create!(user: @researcher, project: @project, role: "researcher")
    _, @write = PersonalAccessToken.issue!(user: @researcher, project: @project, name: "CLI",
      scopes: %w[experiments:read experiments:write], expires_at: 1.day.from_now)

    host = Resources::Host.create!(resource_id: TARGET, role: "target", state: "available")
    instrument = Resources::Instrument.create!(resource_id: "reg:instrument/otii-01", host: host, model: "Otii Arc")
    channel = Resources::Channel.create!(resource_id: CHANNEL, instrument: instrument, capability: CAPABILITY)
    channel.transition_to!(:commissioning)
    channel.transition_to!(:available)

    @manifest = accepted_manifest
    @run_id, @attempt_id, @secret = start_run(@manifest)
  end

  def body = JSON.parse(response.body)

  def accepted_manifest
    content = {
      "measurement" => { "instruments" => [ { "kind" => "otii_arc", "schema_version" => "1.0.0", "resource_id" => CHANNEL, "config" => {} } ] },
      "resources" => { "target" => TARGET }
    }
    manifest = Experiments::Plan.create!(project: @project, title: "Plan", created_by_id: @researcher.id)
      .manifests.create!(revision: 1, schema_version: "0.1.0", content: content)
    manifest.accept!
    manifest
  end

  def start_run(manifest, index: nil)
    params = index ? { repetition_index: index } : {}
    post api_project_manifest_runs_path(@project.public_id, manifest.id), params: params,
      headers: { "Authorization" => "Bearer #{@write}" }, as: :json
    target_grant = body["grants"].find { |g| g["role"] == "target" }
    [ body.dig("run", "public_id"), body.dig("attempt", "public_id"), target_grant["secret"] ]
  end

  def report(operation, attempt_id: @attempt_id, secret: @secret, machine: TARGET)
    post api_agent_attempt_events_path(attempt_id),
      params: { machine_identity: machine, operation: operation },
      headers: { "Authorization" => "Bearer #{secret}" }, as: :json
  end

  test "a valid grant drives the attempt state machine and is idempotent" do
    report("prepare")
    report("start")
    assert_response :success
    assert_equal "running", body.dig("attempt", "state")

    report("start") # idempotent re-report
    assert_response :success
    assert_equal "running", body.dig("attempt", "state")

    report("complete")
    assert_response :success
    assert_equal "succeeded", body.dig("attempt", "state")
  end

  test "progress is a heartbeat that drives no transition" do
    report("prepare")
    report("start")
    report("progress")
    assert_response :success
    assert_equal "running", body.dig("attempt", "state")
  end

  test "a wrong machine or unpermitted operation is refused and changes no state" do
    report("start", machine: "reg:host/evil")
    assert_response :forbidden
    assert_equal "machine_mismatch", body["error"]

    report("deploy") # not in the target grant's operations
    assert_response :forbidden
    assert_equal "operation_not_permitted", body["error"]

    assert_equal "pending", Experiments::Attempt.find_by!(public_id: @attempt_id).state
  end

  test "an unknown grant is rejected" do
    report("start", secret: "vfgrant_bogus")
    assert_response :unauthorized
    assert_equal "invalid_grant", body["error"]
  end

  test "a grant for a different attempt is refused" do
    # A distinct attempt (built directly), against which our grant is not valid.
    other = @manifest.start_repetition!(index: 9).start_attempt!
    report("start", attempt_id: other.public_id)
    assert_response :forbidden
    assert_equal "grant_attempt_mismatch", body["error"]
  end

  test "a fenced grant whose lease was superseded cannot change state" do
    Resources::Reservation.find_by!(held_by: "run:#{@run_id}").acquire_lease!(ttl: 1.hour)
    report("prepare")
    report("start")
    assert_response :conflict
    assert_equal "lease_fenced", body["error"]
    assert_equal "pending", Experiments::Attempt.find_by!(public_id: @attempt_id).state
  end

  test "an illegal transition is rejected" do
    report("complete") # complete before start is refused
    assert_response :unprocessable_entity
    assert_equal "complete_before_start", body["error"]
  end

  def reservation_state = Resources::Reservation.find_by!(held_by: "run:#{@run_id}").state
  def run_state = Experiments::Run.find_by!(public_id: @run_id).state

  test "complete finishes the run and releases the channel for the next run" do
    report("prepare")
    report("start")
    assert_equal "active", reservation_state
    report("complete")
    assert_response :success
    assert_equal "finished", run_state
    assert_equal "released", reservation_state

    report("complete") # idempotent re-report
    assert_response :success
    assert_equal "released", reservation_state

    start_run(@manifest)
    assert_response :created, "the channel is free again"
  end

  test "fail fails the run and releases the channel" do
    report("prepare")
    report("start")
    report("fail")
    assert_response :success
    assert_equal "failed", run_state
    assert_equal "released", reservation_state
    start_run(@manifest)
    assert_response :created
  end

  test "a fenced or invalid report releases nothing" do
    report("complete") # complete before start is an invalid transition
    assert_response :unprocessable_entity
    assert_equal "active", reservation_state

    report("prepare")
    report("start")
    Resources::Reservation.find_by!(held_by: "run:#{@run_id}").acquire_lease!(ttl: 1.hour)
    report("complete")
    assert_response :conflict
    assert_equal "active", reservation_state
    assert_equal "active", run_state
  end
end
