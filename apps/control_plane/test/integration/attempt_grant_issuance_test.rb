require "test_helper"

class AttemptGrantIssuanceTest < ActionDispatch::IntegrationTest
  CAPABILITY = {
    "measurement_class" => "hardware_measured", "observable" => "power", "boundary" => "ac_wall",
    "clock" => { "source" => "ntp_disciplined", "alignable" => true },
    "channels" => [ { "id" => "ch_p", "quantity" => "power", "unit" => "W" } ]
  }.freeze
  CHANNEL = "reg:channel/otii-01-main".freeze
  TARGET = "reg:host/pi-01".freeze
  LOGGER = "reg:host/logger-01".freeze

  setup do
    @researcher = User.create!(email_address: "grant-researcher@example.test", password: "a-very-long-secret")
    @project = Project.create!(name: "Grant lab")
    Membership.create!(user: @researcher, project: @project, role: "researcher")
    _, @write = PersonalAccessToken.issue!(user: @researcher, project: @project, name: "CLI",
      scopes: %w[experiments:read experiments:write], expires_at: 1.day.from_now)

    host = Resources::Host.create!(resource_id: TARGET, role: "target", state: "available")
    instrument = Resources::Instrument.create!(resource_id: "reg:instrument/otii-01", host: host, model: "Otii Arc")
    channel = Resources::Channel.create!(resource_id: CHANNEL, instrument: instrument, capability: CAPABILITY)
    channel.transition_to!(:commissioning)
    channel.transition_to!(:available)
  end

  def write_headers = { "Authorization" => "Bearer #{@write}" }
  def body = JSON.parse(response.body)

  def manifest_with(resources:)
    content = {
      "measurement" => { "instruments" => [ { "kind" => "otii_arc", "schema_version" => "1.0.0", "resource_id" => CHANNEL, "config" => {} } ] },
      "resources" => resources
    }
    manifest = Experiments::Plan.create!(project: @project, title: "Plan", created_by_id: @researcher.id)
      .manifests.create!(revision: 1, schema_version: "0.1.0", content: content)
    manifest.accept!
    manifest
  end

  def start(manifest)
    post api_project_manifest_runs_path(@project.public_id, manifest.id), headers: write_headers, as: :json
  end

  test "starting a run issues scoped attempt grants per participant" do
    manifest = manifest_with(resources: { "target" => TARGET, "collector_host" => LOGGER })
    start(manifest)
    assert_response :created

    grants = body["grants"].index_by { |g| g["role"] }
    assert_equal %w[collector target].sort, grants.keys.sort
    assert grants["target"]["secret"].start_with?("vfgrant_")
    assert_equal TARGET, grants["target"]["machine_identity"]
    assert_includes grants["collector"]["resource_refs"], CHANNEL   # collector may touch the channel
    assert_includes grants["collector"]["operations"], "collect"
  end

  test "an issued grant authorizes its machine and operation and refuses others" do
    manifest = manifest_with(resources: { "target" => TARGET })
    start(manifest)
    secret = body.dig("grants", 0, "secret")

    grant = Resources::AttemptGrant.authorize!(secret: secret, machine_identity: TARGET, operation: "start")
    assert_equal TARGET, grant.machine_identity

    assert_raises(Resources::AttemptGrant::WrongMachine) do
      Resources::AttemptGrant.authorize!(secret: secret, machine_identity: "reg:host/evil", operation: "start")
    end
    assert_raises(Resources::AttemptGrant::NotPermitted) do
      Resources::AttemptGrant.authorize!(secret: secret, machine_identity: TARGET, operation: "collect")
    end
  end

  test "only hashes are stored and the secret never recurs" do
    manifest = manifest_with(resources: { "target" => TARGET })
    start(manifest)
    secret = body.dig("grants", 0, "secret")
    assert_nil Resources::AttemptGrant.find_by(token_digest: secret)
    refute Resources::AttemptGrant.pluck(:token_digest).include?(secret)
  end

  test "a run without participant resources issues no grants" do
    content = { "measurement" => { "instruments" => [ { "kind" => "otii_arc", "schema_version" => "1.0.0", "resource_id" => CHANNEL, "config" => {} } ] } }
    manifest = Experiments::Plan.create!(project: @project, title: "No participants", created_by_id: @researcher.id)
      .manifests.create!(revision: 1, schema_version: "0.1.0", content: content)
    manifest.accept!

    start(manifest)
    assert_response :created
    assert_empty body["grants"]
    assert_equal 0, Resources::AttemptGrant.count
  end

  test "a bare manifest with no instruments issues no grants and makes no reservation" do
    manifest = Experiments::Plan.create!(project: @project, title: "Bare", created_by_id: @researcher.id)
      .manifests.create!(revision: 1, schema_version: "0.1.0", content: { "x" => 1 })
    manifest.accept!

    start(manifest)
    assert_response :created
    assert_empty body["grants"]
    assert_equal 0, Resources::Reservation.count
  end
end
