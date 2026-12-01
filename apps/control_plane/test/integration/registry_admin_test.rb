require "test_helper"

# Device commissioning + agent connectivity: a lab admin commissions the
# host/instrument/channel tree; any member reads the catalog; and an agent that
# reports into a run surfaces as "last seen" on its channel and on the run's
# agent-activity timeline.
class RegistryAdminTest < ActionDispatch::IntegrationTest
  CAPABILITY = {
    "measurement_class" => "hardware_measured", "observable" => "power", "boundary" => "dc_rail",
    "clock" => { "source" => "device_monotonic", "alignable" => true },
    "channels" => [ { "id" => "ch_p", "quantity" => "power", "unit" => "W" } ]
  }.freeze

  setup do
    @admin = User.create!(email_address: "lab-admin@example.test", password: "a-very-long-secret", lab_operator: true)
    @researcher = User.create!(email_address: "reg-researcher@example.test", password: "a-very-long-secret")
    @project = Project.create!(name: "Reg lab")
    Membership.create!(user: @researcher, project: @project, role: "researcher")
    _, @write = PersonalAccessToken.issue!(user: @researcher, project: @project, name: "CLI",
      scopes: %w[experiments:read experiments:write], expires_at: 1.day.from_now)
  end

  def body = JSON.parse(response.body)

  # Session (browser) auth needs a CSRF token; capture one per login.
  def login(user)
    get api_csrf_path
    @csrf = JSON.parse(response.body).fetch("csrf_token")
    post api_session_path, params: { email_address: user.email_address, password: "a-very-long-secret" },
      headers: { "X-CSRF-Token" => @csrf }, as: :json
    assert_response :created
  end

  def session_post(path, params)
    post path, params: params, headers: { "X-CSRF-Token" => @csrf }, as: :json
  end

  def commission_tree
    session_post api_registry_hosts_path, { slug: "pi-01", role: "collector" }
    assert_response :created
    session_post api_registry_instruments_path, { host_resource_id: "reg:host/pi-01", slug: "ina260", model: "INA260" }
    assert_response :created
    session_post api_registry_channels_path, { instrument_resource_id: "reg:instrument/ina260",
      slug: "pi-01-dc", capability: CAPABILITY }
    assert_response :created
    session_post transition_api_registry_channels_path, { resource_id: "reg:channel/pi-01-dc", state: "commissioning" }
    session_post transition_api_registry_channels_path, { resource_id: "reg:channel/pi-01-dc", state: "available" }
    assert_response :success
  end

  test "a lab admin commissions the device tree to available" do
    login(@admin)
    commission_tree

    get api_registry_devices_path
    assert_response :success
    host = body["hosts"].sole
    assert_equal "reg:host/pi-01", host["resource_id"]
    channel = host["instruments"].sole["channels"].sole
    assert_equal "available", channel["state"]
    assert_equal "hardware_measured", channel["measurement_class"]
    assert_equal "dc_rail", channel["boundary"]
    assert body["can_manage"]
  end

  test "a non-admin reads the catalog but cannot commission" do
    login(@admin)
    commission_tree

    login(@researcher)
    get api_registry_devices_path
    assert_response :success
    assert_not body["can_manage"]

    session_post api_registry_hosts_path, { slug: "rogue", role: "collector" }
    assert_response :forbidden
    assert_equal "lab_admin_required", body["error"]
  end

  test "an agent reporting into a run surfaces as last-seen and on the timeline" do
    login(@admin)
    commission_tree

    # A manifest that reserves the channel and names a collector host, so run
    # start issues a collector grant scoped to the channel.
    content = {
      "measurement" => { "instruments" => [ { "kind" => "ina260", "schema_version" => "1.0.0",
        "resource_id" => "reg:channel/pi-01-dc", "config" => {} } ] },
      "resources" => { "collector_host" => "reg:host/pi-01" }
    }
    manifest = Experiments::Plan.create!(project: @project, title: "Plan", created_by_id: @researcher.id)
      .manifests.create!(revision: 1, schema_version: "0.1.0", content: content)
    manifest.accept!

    post api_project_manifest_runs_path(@project.public_id, manifest.id),
      headers: { "Authorization" => "Bearer #{@write}" }, as: :json
    assert_response :created
    run_id = body.dig("run", "public_id")
    attempt_id = body.dig("attempt", "public_id")
    collector = body["grants"].find { |g| g["role"] == "collector" }

    # The agent presents its grant, acknowledges the attempt, and reports it has started.
    post api_agent_attempt_events_path(attempt_id),
      params: { machine_identity: collector["machine_identity"], operation: "prepare" },
      headers: { "Authorization" => "Bearer #{collector['secret']}" }, as: :json
    post api_agent_attempt_events_path(attempt_id),
      params: { machine_identity: collector["machine_identity"], operation: "start" },
      headers: { "Authorization" => "Bearer #{collector['secret']}" }, as: :json
    assert_response :success

    # The channel now shows the agent's last contact.
    login(@admin)
    get api_registry_devices_path
    channel = body["hosts"].sole["instruments"].sole["channels"].sole
    assert_not_nil channel["last_seen_at"]
    assert_equal "reg:host/pi-01", channel["last_seen_by"]

    # The run's agent timeline records the start.
    get agent_events_api_project_run_path(@project.public_id, run_id),
      headers: { "Authorization" => "Bearer #{@write}" }, as: :json
    assert_response :success
    assert_equal %w[prepare start], body["events"].map { |e| e["operation"] }
    assert(body["events"].all? { |e| e["outcome"] == "allowed" })
  end

  test "an INA260 is commissioned with its I2C connection, which is validated" do
    login(@admin)
    session_post api_registry_hosts_path, { slug: "pi-02", role: "collector" }
    session_post api_registry_instruments_path, { host_resource_id: "reg:host/pi-02", slug: "ina260-bad", model: "INA260",
      driver: "ina260", connection: { i2c_bus: 1, address: 0x50 } }
    assert_response :unprocessable_entity
    assert_match(/INA260 I2C address/, body["details"].join)

    session_post api_registry_instruments_path, { host_resource_id: "reg:host/pi-02", slug: "ina260-x", model: "INA260",
      driver: "ina260", connection: { i2c_bus: 1, address: 0x40, password: "nope" } }
    assert_response :created
    assert_equal({ "i2c_bus" => 1, "address" => 64 }, body.dig("instrument", "connection"), "unknown fields are dropped")

    session_post api_registry_instruments_path, { host_resource_id: "reg:host/pi-02", slug: "ina260-noconn", model: "INA260",
      driver: "ina260" }
    assert_response :unprocessable_entity, "an INA260 needs its bus and address"

    get api_registry_devices_path
    instrument = body["hosts"].find { |h| h["resource_id"] == "reg:host/pi-02" }["instruments"].first
    assert_equal({ "i2c_bus" => 1, "address" => 64 }, instrument["connection"])
  end
end
