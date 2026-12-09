require "test_helper"

# Always-on device agents (vf-agent --daemon): a lab operator issues a
# revocable device token for a host; the agent heartbeats with it, reports its
# inventory (on start and on request), and claims the participant roles queued
# for its host, receiving each attempt grant only at claim time.
class DeviceAgentTest < ActionDispatch::IntegrationTest
  CAPABILITY = {
    "measurement_class" => "hardware_measured", "observable" => "power", "boundary" => "dc_rail",
    "clock" => { "source" => "host_utc", "alignable" => true },
    "channels" => [ { "id" => "pmic-total", "quantity" => "power", "unit" => "W" } ]
  }.freeze
  PI = "reg:host/pi-01".freeze
  CHANNEL = "reg:channel/pi-01-pmic".freeze
  PASSWORD = "a-very-long-secret".freeze

  setup do
    @admin = User.create!(email_address: "dev-admin@example.test", password: PASSWORD, lab_operator: true)
    @researcher = User.create!(email_address: "dev-researcher@example.test", password: PASSWORD)
    @project = Project.create!(name: "Device lab")
    Membership.create!(user: @researcher, project: @project, role: "researcher")
    _, @write = PersonalAccessToken.issue!(user: @researcher, project: @project, name: "CLI",
      scopes: %w[experiments:read experiments:write], expires_at: 1.day.from_now)
    @host = Resources::Host.create!(resource_id: PI, role: "target", state: "available")
    instrument = Resources::Instrument.create!(resource_id: "reg:instrument/pi-01-pmic", host: @host, model: "Pi 5 PMIC")
    channel = Resources::Channel.create!(resource_id: CHANNEL, instrument: instrument, capability: CAPABILITY)
    channel.transition_to!(:commissioning)
    channel.transition_to!(:available)
  end

  def body = JSON.parse(response.body)

  def login(user)
    get api_csrf_path
    @csrf = JSON.parse(response.body).fetch("csrf_token")
    post api_session_path, params: { email_address: user.email_address, password: PASSWORD },
      headers: { "X-CSRF-Token" => @csrf }, as: :json
    assert_response :created
  end

  def issue_token
    login(@admin)
    post api_registry_host_tokens_path("pi-01"), params: { name: "pi agent" }, headers: { "X-CSRF-Token" => @csrf }, as: :json
    assert_response :created
    body
  end

  def heartbeat(secret, info: { "version" => "0.2.0", "arch" => "aarch64" }, inventory: nil)
    params = { info: info }
    params[:inventory] = inventory if inventory
    post api_agent_device_heartbeat_path, params: params, headers: { "Authorization" => "Bearer #{secret}" }, as: :json
  end

  def start_run(resources)
    content = {
      "measurement" => { "instruments" => [ { "kind" => "pi5_pmic", "schema_version" => "1.0.0", "resource_id" => CHANNEL, "config" => {} } ] },
      "resources" => resources
    }
    manifest = Experiments::Plan.create!(project: @project, title: "Pi plan", created_by_id: @researcher.id)
      .manifests.create!(revision: 1, schema_version: "0.1.0", content: content)
    manifest.accept!
    post api_project_manifest_runs_path(@project.public_id, manifest.id), headers: { "Authorization" => "Bearer #{@write}" }, as: :json
    assert_response :created
    body
  end

  test "a lab operator issues a device token once; only its digest is stored" do
    issued = issue_token
    assert_match(/\Avfdev_/, issued["secret"])
    assert_equal PI, issued["machine_identity"]
    refute Resources::HostToken.pluck(:token_digest).include?(issued["secret"])

    login(@researcher)
    post api_registry_host_tokens_path("pi-01"), params: { name: "x" }, headers: { "X-CSRF-Token" => @csrf }, as: :json
    assert_response :forbidden
  end

  test "a heartbeat marks the device online and stores its inventory; a refresh asks for it again" do
    secret = issue_token["secret"]

    heartbeat(secret)
    assert_response :ok
    assert_equal PI, body["machine_identity"]
    assert_equal true, body["refresh_inventory"], "no inventory yet"
    assert @host.reload.agent_online?
    assert_equal "aarch64", @host.agent_info["arch"]

    inventory = { "os" => { "pretty_name" => "Debian GNU/Linux 12 (bookworm)" }, "memory" => { "total_bytes" => 8_000_000_000 },
                  "sources" => [ { "kind" => "pi5_pmic", "available" => true }, { "kind" => "powerjoular", "available" => true } ] }
    heartbeat(secret, inventory: inventory)
    assert_equal false, body["refresh_inventory"]
    assert_equal 8_000_000_000, @host.reload.inventory.dig("memory", "total_bytes")
    assert_equal %w[pi5_pmic powerjoular], @host.detected_sources.map { |s| s["kind"] }

    post refresh_api_registry_host_path("pi-01"), headers: { "X-CSRF-Token" => @csrf }, as: :json
    assert_response :accepted
    heartbeat(secret)
    assert_equal true, body["refresh_inventory"]

    get api_registry_devices_path
    agent = body["hosts"].find { |h| h["resource_id"] == PI }["agent"]
    assert agent["online"]
    assert agent["refresh_pending"]
    assert_equal [ "pi agent" ], agent["tokens"].map { |t| t["name"] }
  end

  test "a revoked or unknown token is refused" do
    issued = issue_token
    heartbeat("vfdev_nope")
    assert_response :unauthorized

    delete api_registry_host_token_path("pi-01", issued.dig("token", "id")), headers: { "X-CSRF-Token" => @csrf }
    assert_response :no_content
    heartbeat(issued["secret"])
    assert_response :unauthorized
  end

  test "a role on an enrolled host is queued and its grant issued only when the agent claims it" do
    secret = issue_token["secret"]
    started = start_run({ "target" => PI, "collector_host" => "reg:host/logger-01" })
    assert_equal [ "collector" ], started["grants"].map { |g| g["role"] }, "only the local participant gets a grant now"
    assert_equal 1, Resources::AgentAssignment.pending.count

    heartbeat(secret)
    claimed = body["assignments"]
    assert_equal 1, claimed.size
    assert_equal "target", claimed[0]["role"]
    assert claimed[0]["ready_timeout_s"].positive?

    # The handed-over grant works for this machine, like any attempt grant.
    grant = Resources::AttemptGrant.authorize!(secret: claimed[0]["grant"], machine_identity: PI, operation: "start")
    assert_equal claimed[0]["attempt"], grant.attempt_ref

    heartbeat(secret)
    assert_empty body["assignments"], "a claimed role is handed over once"
  end

  test "an assignment whose attempt has concluded is expired, not handed over" do
    secret = issue_token["secret"]
    started = start_run({ "target" => PI })
    attempt = Experiments::Attempt.find_by!(public_id: started.dig("run", "latest_attempt", "id") || Resources::AgentAssignment.last.attempt_ref)
    attempt.transition_to!(:failed)

    heartbeat(secret)
    assert_empty body["assignments"]
    assert_equal "expired", Resources::AgentAssignment.last.state
  end

  test "a detected source is added as an available instrument channel; an undetected one is refused" do
    secret = issue_token["secret"]
    heartbeat(secret, inventory: { "sources" => [ { "kind" => "powerjoular", "available" => true },
                                                 { "kind" => "codecarbon", "available" => false } ] })

    post commission_source_api_registry_host_path("pi-01", kind: "powerjoular"), headers: { "X-CSRF-Token" => @csrf }, as: :json
    assert_response :created
    channel = Resources::Channel.find_by!(resource_id: body.dig("channel", "resource_id"))
    assert_equal "reg:channel/pi-01-powerjoular", channel.resource_id
    assert channel.available?
    assert_equal %w[software_estimated power other], channel.capability.values_at("measurement_class", "observable", "boundary")
    assert_equal "powerjoular", channel.instrument.driver

    post commission_source_api_registry_host_path("pi-01", kind: "powerjoular"), headers: { "X-CSRF-Token" => @csrf }, as: :json
    assert_response :created, "adding it again returns the same channel"
    assert_equal 1, Resources::Channel.where(resource_id: "reg:channel/pi-01-powerjoular").count

    post commission_source_api_registry_host_path("pi-01", kind: "codecarbon"), headers: { "X-CSRF-Token" => @csrf }, as: :json
    assert_response :unprocessable_entity
    assert_equal "source_not_detected", body["error"]
  end

  test "adding a machine can issue its first token, and the machine goes into service when its agent connects" do
    login(@admin)
    post api_registry_hosts_path, params: { slug: "pi-02", role: "target", issue_token: true }, headers: { "X-CSRF-Token" => @csrf }, as: :json
    assert_response :created
    assert_match(/\Avfdev_/, body["secret"])
    host = Resources::Host.find_by!(resource_id: "reg:host/pi-02")
    assert_equal "planned", host.state

    heartbeat(body["secret"])
    assert_equal "available", host.reload.state

    get api_registry_host_path("pi-02")
    assert_response :ok
    assert_equal "pi-02", body.dig("host", "slug")
    assert body.dig("host", "agent", "online")
  end

  test "detected sources become instruments automatically and follow detection" do
    secret = issue_token["secret"]
    heartbeat(secret, inventory: { "sources" => [ { "kind" => "pi5_pmic", "available" => true },
                                                 { "kind" => "codecarbon", "available" => false } ] })
    channel = Resources::Channel.find_by!(resource_id: "reg:channel/pi-01-pi5-pmic")
    assert channel.available?
    assert_equal "hardware_measured", channel.capability["measurement_class"]
    assert_nil Resources::Channel.find_by(resource_id: "reg:channel/pi-01-codecarbon")

    get api_registry_host_path("pi-01")
    auto = body.dig("host", "instruments").find { |i| i["resource_id"] == "reg:instrument/pi-01-pi5-pmic" }
    assert auto["auto"]
    refute body.dig("host", "instruments").find { |i| i["resource_id"] == "reg:instrument/pi-01-pmic" }["auto"], "hand-added"

    heartbeat(secret, inventory: { "sources" => [ { "kind" => "pi5_pmic", "available" => false } ] })
    assert_equal "maintenance", channel.reload.state, "no longer detected: not offered to manifests"
    heartbeat(secret, inventory: { "sources" => [ { "kind" => "pi5_pmic", "available" => true } ] })
    assert_equal "available", channel.reload.state
  end

  test "decommissioning retires the machine and its instruments and cuts off its agent" do
    secret = issue_token["secret"]
    heartbeat(secret, inventory: { "sources" => [ { "kind" => "powerjoular", "available" => true } ] })

    post decommission_api_registry_host_path("pi-01"), headers: { "X-CSRF-Token" => @csrf }, as: :json
    assert_response :ok
    assert_equal "retired", @host.reload.state
    assert @host.instruments.flat_map(&:channels).all? { |c| c.state == "retired" }
    assert @host.instruments.all? { |i| i.state == "retired" }
    assert @host.tokens.all?(&:revoked_at)

    heartbeat(secret)
    assert_response :unauthorized
  end

  test "a machine whose channel a run holds cannot be decommissioned" do
    issue_token
    start_run({ "target" => PI })
    post decommission_api_registry_host_path("pi-01"), headers: { "X-CSRF-Token" => @csrf }, as: :json
    assert_response :conflict
    assert_equal "machine_in_use", body["error"]
    assert_equal "available", @host.reload.state
  end

  test "a local load generator cannot start before the device agent has claimed and acknowledged its roles" do
    secret = issue_token["secret"]
    started = start_run({ "target" => PI, "collector_host" => PI, "load_generator" => "reg:host/loadgen-local" })
    lg = started["grants"].find { |g| g["role"] == "load_generator" }
    report = lambda do |operation, grant_secret, machine|
      post api_agent_attempt_events_path(lg["attempt_ref"]), params: { machine_identity: machine, operation: operation },
        headers: { "Authorization" => "Bearer #{grant_secret}" }, as: :json
    end

    report.call("prepare", lg["secret"], "reg:host/loadgen-local")
    assert_response :success
    report.call("start", lg["secret"], "reg:host/loadgen-local")
    assert_response :conflict, "the Pi's roles are only queued: the load generator must wait for them"
    assert_equal "participants_not_ready", body["error"]
    assert_equal %w[collector target], body["missing"].sort

    heartbeat(secret)
    claimed = body["assignments"].to_h { |a| [ a["role"], a["grant"] ] }
    assert_equal %w[collector target], claimed.keys.sort
    report.call("start", lg["secret"], "reg:host/loadgen-local")
    assert_response :conflict, "claimed but not yet acknowledged"
  end
end
