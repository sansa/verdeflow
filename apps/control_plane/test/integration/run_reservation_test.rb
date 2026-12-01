require "test_helper"

class RunReservationTest < ActionDispatch::IntegrationTest
  CAPABILITY = {
    "measurement_class" => "hardware_measured", "observable" => "power", "boundary" => "ac_wall",
    "clock" => { "source" => "ntp_disciplined", "alignable" => true },
    "channels" => [ { "id" => "ch_p", "quantity" => "power", "unit" => "W" } ]
  }.freeze

  setup do
    @researcher = User.create!(email_address: "sched-researcher@example.test", password: "a-very-long-secret")
    @project = Project.create!(name: "Scheduling lab")
    Membership.create!(user: @researcher, project: @project, role: "researcher")
    _, @write = PersonalAccessToken.issue!(user: @researcher, project: @project, name: "CLI",
      scopes: %w[experiments:read experiments:write], expires_at: 1.day.from_now)

    host = Resources::Host.create!(resource_id: "reg:host/pi-01", role: "target", state: "available")
    @instrument = Resources::Instrument.create!(resource_id: "reg:instrument/otii-01", host: host, model: "Otii Arc")
  end

  def commission(ref)
    channel = Resources::Channel.create!(resource_id: ref, instrument: @instrument, capability: CAPABILITY)
    channel.transition_to!(:commissioning)
    channel.transition_to!(:available)
    ref
  end

  def write_headers = { "Authorization" => "Bearer #{@write}" }
  def body = JSON.parse(response.body)

  def accepted_manifest(instrument_ref:)
    content = { "measurement" => { "instruments" => [
      { "kind" => "otii_arc", "schema_version" => "1.0.0", "resource_id" => instrument_ref, "config" => {} }
    ] } }
    manifest = Experiments::Plan.create!(project: @project, title: "Plan", created_by_id: @researcher.id)
      .manifests.create!(revision: 1, schema_version: "0.1.0", content: content)
    manifest.accept!
    manifest
  end

  def start_run(manifest, **params)
    post api_project_manifest_runs_path(@project.public_id, manifest.id), params: params, headers: write_headers, as: :json
  end

  test "starting a run reserves the manifest's channel and leases it" do
    ref = commission("reg:channel/otii-01-main")
    manifest = accepted_manifest(instrument_ref: ref)

    start_run(manifest)
    assert_response :created
    run_id = body.dig("run", "public_id")

    reservation = Resources::Reservation.find_by!(held_by: "run:#{run_id}")
    assert_equal "active", reservation.state
    assert_equal [ ref ], reservation.claims.active.pluck(:resource_ref)
    assert reservation.current_lease.present?
  end

  test "an uncommissioned channel fails the start and creates no run" do
    pending = Resources::Channel.create!(resource_id: "reg:channel/pending", instrument: @instrument, capability: CAPABILITY)
    manifest = accepted_manifest(instrument_ref: pending.resource_id)

    start_run(manifest)
    assert_response :unprocessable_entity
    assert_equal "resource_unavailable", body["error"]
    assert_equal "reg:channel/pending", body["resource"]
    assert_equal 0, manifest.runs.count
  end

  test "a channel already held by another run conflicts and creates no run" do
    ref = commission("reg:channel/otii-01-main")
    manifest = accepted_manifest(instrument_ref: ref)

    start_run(manifest, repetition_index: 1)
    assert_response :created

    start_run(manifest, repetition_index: 2)  # same channel, still held
    assert_response :conflict
    assert_equal "resource_conflict", body["error"]
    assert_nil manifest.runs.find_by(repetition_index: 2)
  end

  test "cancelling a run releases its channel for reuse" do
    ref = commission("reg:channel/otii-01-main")
    manifest = accepted_manifest(instrument_ref: ref)

    start_run(manifest, repetition_index: 1)
    first_run_id = body.dig("run", "public_id")
    patch api_project_run_path(@project.public_id, first_run_id), params: { state: "cancelled" }, headers: write_headers, as: :json
    assert_response :success
    assert_equal "released", Resources::Reservation.find_by!(held_by: "run:#{first_run_id}").state

    start_run(manifest, repetition_index: 2)  # channel is free again
    assert_response :created
    assert_equal 1, Resources::ResourceClaim.active.where(resource_ref: ref).count
  end

  test "a manifest without instrument references starts without a reservation" do
    manifest = Experiments::Plan.create!(project: @project, title: "Bare", created_by_id: @researcher.id)
      .manifests.create!(revision: 1, schema_version: "0.1.0", content: { "x" => 1 })
    manifest.accept!

    start_run(manifest)
    assert_response :created
    assert_equal 0, Resources::Reservation.count
  end
end
