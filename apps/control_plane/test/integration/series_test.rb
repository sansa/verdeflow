require "test_helper"

# Manifest-driven load series (#26): the manifest's http_load 1.1.0 workload is
# what the load generator sends (load spec), its repetitions and idle baseline
# define the series, and runs report load and net figures.
class SeriesTest < ActionDispatch::IntegrationTest
  include ActiveJob::TestHelper

  CHANNEL = "reg:channel/series-rapl".freeze
  CAPABILITY = {
    "measurement_class" => "software_estimated", "observable" => "energy_counter", "boundary" => "component_rapl",
    "clock" => { "source" => "host_utc", "alignable" => true }, "counter" => { "reset_tolerance" => 0 },
    "channels" => [ { "id" => "rapl-package", "quantity" => "energy", "unit" => "J" } ]
  }.freeze
  RESOURCES = { "collector_host" => "reg:host/series-collector", "target" => "reg:host/series-target",
                "load_generator" => "reg:host/series-loadgen" }.freeze

  def workload(requests: nil)
    { "kind" => "http_load", "schema_version" => "1.1.0", "config" => {
      "target_url" => "http://127.0.0.1:9966/petclinic", "concurrency" => 8,
      "requests" => requests || [
        { "name" => "list owners", "path" => "api/owners", "weight" => 3 },
        { "method" => "POST", "path" => "/api/owners", "headers" => { "X-Test" => "1" },
          "body" => { "firstName" => "Load", "lastName" => "Test" } }
      ] } }
  end

  def content(**over)
    { "schema_version" => "0.1.0", "repetitions" => 2, "ordering" => { "randomize" => false },
      "method" => { "warmup_s" => 10, "measurement_window_s" => 30, "baseline" => "idle", "cooldown_s" => 0 },
      "workload" => workload,
      "measurement" => { "instruments" => [ { "kind" => "rapl", "schema_version" => "1.1.0", "resource_id" => CHANNEL,
                                              "config" => { "zone_path" => "/sys/class/powercap/intel-rapl:0" } } ] },
      "resources" => RESOURCES }.merge(over.transform_keys(&:to_s))
  end

  setup do
    @previous_adapter = ActiveJob::Base.queue_adapter
    ActiveJob::Base.queue_adapter = :test
    @owner = User.create!(email_address: "series@example.test", password: "a-very-long-secret")
    @project = Project.create!(name: "Series lab")
    Membership.create!(user: @owner, project: @project, role: "researcher")
    _, @token = PersonalAccessToken.issue!(user: @owner, project: @project, name: "CLI",
      scopes: %w[experiments:read experiments:write artifacts:read], expires_at: 1.day.from_now)
    host = Resources::Host.create!(resource_id: RESOURCES["collector_host"], role: "collector", state: "available")
    instrument = Resources::Instrument.create!(resource_id: "reg:instrument/series-rapl", host: host, model: "RAPL")
    channel = Resources::Channel.create!(resource_id: CHANNEL, instrument: instrument, capability: CAPABILITY)
    channel.transition_to!(:commissioning)
    channel.transition_to!(:available)
    @plan = Experiments::Plan.create!(project: @project, title: "PetClinic", created_by_id: @owner.id)
  end

  teardown { ActiveJob::Base.queue_adapter = @previous_adapter }

  def body = JSON.parse(response.body)
  def headers = { "Authorization" => "Bearer #{@token}" }

  def accepted_manifest(doc = content)
    post api_project_manifests_path(@project.public_id), params: { plan_id: @plan.public_id, schema_version: "0.1.0", content: doc },
      headers: headers, as: :json
    assert_response :created, body.inspect
    manifest = Experiments::Manifest.find(body.dig("manifest", "id"))
    manifest.accept!
    manifest
  end

  test "the series plan pairs each repetition with a baseline, alternating or seeded" do
    plan = Experiments::Series.plan_for(repetitions: 3, baseline: true)
    assert_equal %w[baseline load load baseline baseline load], plan.map { |s| s["condition"] }
    assert_equal [ 1, 1, 2, 2, 3, 3 ], plan.map { |s| s["repetition"] }
    seeded = ->(seed) { Experiments::Series.plan_for(repetitions: 6, baseline: true, randomize: true, seed: seed) }
    assert_equal seeded.call(7), seeded.call(7), "reproducible from the seed"
    assert_equal %w[load load], Experiments::Series.plan_for(repetitions: 2, baseline: false).map { |s| s["condition"] }
  end

  test "a per-request profile plans one loaded run per request per repetition, sharing the baseline" do
    plan = Experiments::Series.plan_for(repetitions: 2, baseline: true, requests: 3)
    assert_equal 8, plan.size
    first, second = plan.partition { |s| s["repetition"] == 1 }
    assert_equal [ [ "baseline", nil ], [ "load", 0 ], [ "load", 1 ], [ "load", 2 ] ], first.map { |s| s.values_at("condition", "request_index") }
    assert_equal [ [ "load", 1 ], [ "load", 2 ], [ "load", 0 ], [ "baseline", nil ] ], second.map { |s| s.values_at("condition", "request_index") },
      "request order rotates; the baseline moves to the end"
    shuffled = ->(seed) { Experiments::Series.plan_for(repetitions: 3, baseline: true, requests: 4, randomize: true, seed: seed) }
    assert_equal shuffled.call(5), shuffled.call(5)
  end

  test "a series warm-up adds a prime run first that sends the whole mix for series_warmup_s" do
    plan = Experiments::Series.plan_for(repetitions: 2, baseline: true, prime: true)
    assert_equal [ [ 1, "prime", 0 ], [ 2, "baseline", 1 ], [ 3, "load", 1 ] ], plan.first(3).map { |s| s.values_at("position", "condition", "repetition") }
    assert_equal 5, plan.size

    doc = content(method: { "warmup_s" => 5, "measurement_window_s" => 20, "baseline" => "idle", "profile" => "per_request", "series_warmup_s" => 45 })
    manifest = accepted_manifest(doc)
    series = Experiments::Series.for_manifest!(manifest, created_by_id: @owner.id)
    assert_equal "prime", series.plan.first["condition"]
    started = RunStarter.new(manifest, actor: @owner, project: @project).start!(series: series, series_position: 1, condition: "prime")
    assert_equal 45 + ManifestSpec::ACQUISITION_SLACK_S, ManifestSpec.acquisition_s(manifest, run: started.run)
    secret = started.grants.find { |g, _| g.role == "load_generator" }.last
    get api_agent_attempt_load_spec_path(started.attempt.public_id),
      params: { machine_identity: RESOURCES["load_generator"] }, headers: { "Authorization" => "Bearer #{secret}" }
    assert_equal [ "load", 0.0, 45.0, nil ], body.values_at("mode", "warmup_s", "duration_s", "request_index")
    assert_equal 2, body["requests"].size, "the whole mix, not one request"
  end

  test "a profile run's load spec sends only its own request, at the fixed rate" do
    doc = content(method: { "warmup_s" => 5, "measurement_window_s" => 20, "baseline" => "idle", "profile" => "per_request" },
      workload: workload.merge("schema_version" => "1.2.0").deep_merge("config" => { "rate_rps" => 250 }))
    manifest = accepted_manifest(doc)
    series = Experiments::Series.for_manifest!(manifest, created_by_id: @owner.id)
    assert_equal 2 * (1 + 2), series.total
    started = RunStarter.new(manifest, actor: @owner, project: @project)
      .start!(series: series, series_position: 2, condition: "load", request_index: 1)
    secret = started.grants.find { |g, _| g.role == "load_generator" }.last
    get api_agent_attempt_load_spec_path(started.attempt.public_id),
      params: { machine_identity: RESOURCES["load_generator"] }, headers: { "Authorization" => "Bearer #{secret}" }
    assert_equal [ 250.0, 1, "load" ], body.values_at("rate_rps", "request_index", "mode")
    assert_equal [ "POST /api/owners" ], body["requests"].map { |r| r["name"] }, "only request 1, named by method and path"
    assert_equal 1, body["requests"].sole["weight"]
  end

  test "a per-request profile needs an http_load workload" do
    post api_project_manifests_path(@project.public_id),
      params: { plan_id: @plan.public_id, schema_version: "0.1.0",
                content: content(workload: nil, method: { "measurement_window_s" => 5, "profile" => "per_request" }, resources: nil).compact },
      headers: headers, as: :json
    assert_includes body["errors"].map { |e| e["path"] }, "/method/profile"
  end

  test "an http_load workload needs its participants, and a baseline needs a load generator" do
    post api_project_manifests_path(@project.public_id),
      params: { plan_id: @plan.public_id, schema_version: "0.1.0", content: content(resources: { "collector_host" => RESOURCES["collector_host"] }) },
      headers: headers, as: :json
    assert_response :unprocessable_entity
    paths = body["errors"].map { |e| e["path"] }
    assert_includes paths, "/resources/target"
    assert_includes paths, "/resources/load_generator"
    assert_includes paths, "/method/baseline"

    bad_url = content(workload: workload.deep_merge("config" => { "target_url" => "https://secure.test" }))
    post api_project_manifests_path(@project.public_id), params: { plan_id: @plan.public_id, schema_version: "0.1.0", content: bad_url },
      headers: headers, as: :json
    assert_includes body["errors"].map { |e| e["path"] }, "/workload/config/target_url"
  end

  test "the collector acquires for warm-up, window, and slack" do
    manifest = accepted_manifest
    assert_equal 10 + 30 + ManifestSpec::ACQUISITION_SLACK_S, ManifestSpec.acquisition_s(manifest)
  end

  test "the load generator fetches its spec, and a baseline run's spec is idle" do
    manifest = accepted_manifest
    series = Experiments::Series.for_manifest!(manifest, created_by_id: @owner.id)
    started = RunStarter.new(manifest, actor: @owner, project: @project).start!(series: series, series_position: 1, condition: "baseline")
    secret = started.grants.find { |g, _| g.role == "load_generator" }.last

    get api_agent_attempt_load_spec_path(started.attempt.public_id),
      params: { machine_identity: RESOURCES["load_generator"] }, headers: { "Authorization" => "Bearer #{secret}" }
    assert_response :success
    assert_equal "idle", body["mode"]
    assert_equal [ 10.0, 30.0, 8 ], body.values_at("warmup_s", "duration_s", "concurrency")
    assert_equal({ "host" => "127.0.0.1", "port" => 9966, "base_path" => "/petclinic" }, body["target"])
    owners, add = body["requests"]
    assert_equal [ "list owners", "GET", "/petclinic/api/owners", 3, nil ], owners.values_at("name", "method", "path", "weight", "body")
    assert_equal [ "POST", "/petclinic/api/owners", [ [ "X-Test", "1" ] ] ], add.values_at("method", "path", "headers")
    assert_equal({ "firstName" => "Load", "lastName" => "Test" }, JSON.parse(add["body"]), "the body is serialized JSON")

    collector_secret = started.grants.find { |g, _| g.role == "collector" }.last
    get api_agent_attempt_load_spec_path(started.attempt.public_id),
      params: { machine_identity: RESOURCES["collector_host"] }, headers: { "Authorization" => "Bearer #{collector_secret}" }
    assert_response :forbidden, "only the load generator's grant"
  end

  test "warm-up waits for the target to be running" do
    manifest = accepted_manifest
    started = RunStarter.new(manifest, actor: @owner, project: @project).start!
    secret = ->(role) { started.grants.find { |g, _| g.role == role }.last }
    machine = { "target" => RESOURCES["target"], "collector" => RESOURCES["collector_host"], "load_generator" => RESOURCES["load_generator"] }
    report = ->(role, op) {
      post api_agent_attempt_events_path(started.attempt.public_id),
        params: { machine_identity: machine[role], operation: op, source_utc: Time.current.utc.iso8601(6), rtt_s: 0.002 },
        headers: { "Authorization" => "Bearer #{secret.call(role)}" }, as: :json
    }
    %w[target collector load_generator].each { |role| report.call(role, "prepare") }
    report.call("load_generator", "warmup")
    assert_equal "target_not_running", body["error"]
    report.call("collector", "start")
    report.call("target", "start")
    report.call("load_generator", "warmup")
    assert_response :success
  end

  test "starting a series runs its plan, links each loaded run to its baseline, and reports net figures" do
    manifest = accepted_manifest
    launched = []
    power = { "baseline" => 2.0, "load" => 6.0 }
    original = AgentLauncher.instance_method(:run!)
    AgentLauncher.define_method(:run!) do
      run = @started.run
      launched << run.condition
      attempt = @started.attempt
      attempt.transition_to!(:running)
      if run.condition == "load"
        Experiments::ParticipantEvent.create!(attempt_id: attempt.id, role: "load_generator", machine_identity: "x",
          operation: "complete", received_at: Time.current,
          payload: { "kind" => "http_load", "requests" => 6000, "ok" => 6000, "rps" => 200.0, "latency_ms" => { "p50" => 3.0 } })
      end
      Experiments::Result.ingest!(attempt: attempt, document: {
        "measurement_outcome" => "valid", "measurement_class" => "software_estimated",
        "gross_energy_j" => power[run.condition] * 30, "mean_power_w" => power[run.condition],
        "window" => { "duration_s" => 30.0 },
        "provenance" => { "analysis_method" => "energy-v0.1", "analysis_version" => "0.3.0" } })
      attempt.transition_to!(:succeeded)
      RunConclusion.conclude!(attempt.reload) # as the agents' complete/finalize does
      {}
    end
    AgentLauncher.singleton_class.define_method(:available?) { true }

    perform_enqueued_jobs do
      post api_project_manifest_series_index_path(@project.public_id, manifest.id), headers: headers, as: :json
    end
    assert_response :created
    series = Experiments::Series.find_by!(public_id: body.dig("series", "id"))
    assert_equal "finished", series.reload.state, series.error
    assert_equal %w[baseline load load baseline], launched
    assert_equal 4, series.position

    get api_project_manifest_runs_path(@project.public_id, manifest.id), headers: headers
    runs = body["runs"]
    loaded = runs.select { |r| r["condition"] == "load" }
    assert_equal 2, loaded.size
    loaded.each do |r|
      assert r["baseline_run_id"].present?, "linked to its repetition's baseline"
      assert_in_delta 4.0, r["net_power_w"], 1e-9
      assert_in_delta 120.0, r["net_energy_j"], 1e-9
      assert_in_delta 20.0, r["net_mj_per_request"], 1e-9 # 120 J / 6000 requests
      assert_equal 6000, r.dig("load", "requests")
    end
    assert runs.select { |r| r["condition"] == "baseline" }.all? { |r| r["net_power_w"].nil? }

    get export_api_project_manifest_path(@project.public_id, manifest.id), headers: headers
    files = {}
    Zip::InputStream.open(StringIO.new(response.body)) do |zip|
      while (entry = zip.get_next_entry)
        files[entry.name] = zip.read
      end
    end
    table = CSV.parse(files.fetch("runs.csv"), headers: true)
    assert_equal [ "4.0", "120.0", "20.0" ], table.find { |row| row["condition"] == "load" }.values_at("net_power_w", "net_energy_j", "net_mj_per_request")
  ensure
    AgentLauncher.define_method(:run!, original) if original
    AgentLauncher.singleton_class.send(:remove_method, :available?) rescue nil
  end

  test "a profile series links every request's run to its repetition's baseline, with per-request net figures" do
    doc = content(repetitions: 1, method: { "warmup_s" => 0, "measurement_window_s" => 30, "baseline" => "idle", "profile" => "per_request" })
    manifest = accepted_manifest(doc)
    power = { nil => 2.0, 0 => 5.0, 1 => 8.0 } # baseline, list owners, add owner
    original = AgentLauncher.instance_method(:run!)
    AgentLauncher.define_method(:run!) do
      run = @started.run
      attempt = @started.attempt
      attempt.transition_to!(:running)
      if run.condition == "load"
        Experiments::ParticipantEvent.create!(attempt_id: attempt.id, role: "load_generator", machine_identity: "x",
          operation: "complete", received_at: Time.current, payload: { "kind" => "http_load", "requests" => 3000, "rps" => 100.0 })
      end
      Experiments::Result.ingest!(attempt: attempt, document: {
        "measurement_outcome" => "valid", "measurement_class" => "software_estimated",
        "gross_energy_j" => power[run.request_index] * 30, "mean_power_w" => power[run.request_index], "window" => { "duration_s" => 30.0 },
        "provenance" => { "analysis_method" => "energy-v0.1", "analysis_version" => "0.3.0" } })
      attempt.transition_to!(:succeeded)
      RunConclusion.conclude!(attempt.reload)
      {}
    end
    AgentLauncher.singleton_class.define_method(:available?) { true }
    perform_enqueued_jobs do
      post api_project_manifest_series_index_path(@project.public_id, manifest.id), headers: headers, as: :json
    end
    get api_project_manifest_runs_path(@project.public_id, manifest.id), headers: headers
    loads = body["runs"].select { |r| r["condition"] == "load" }.sort_by { |r| r["request_index"] }
    assert_equal [ "list owners", "POST /api/owners" ], loads.map { |r| r["request_name"] }
    baseline_id = body["runs"].find { |r| r["condition"] == "baseline" }["public_id"]
    assert loads.all? { |r| r["baseline_run_id"] == baseline_id }, "all share the repetition's baseline"
    assert_equal [ 30.0, 60.0 ], loads.map { |r| r["net_mj_per_request"].round(6) } # (5-2)*30/3000 J, (8-2)*30/3000 J
  ensure
    AgentLauncher.define_method(:run!, original) if original
    AgentLauncher.singleton_class.send(:remove_method, :available?) rescue nil
  end

  test "a run whose agents exit without concluding is failed and frees its channel for the next run" do
    manifest = accepted_manifest(content(repetitions: 1, method: { "warmup_s" => 0, "measurement_window_s" => 5, "baseline" => "idle" }))
    original = AgentLauncher.instance_method(:run!)
    AgentLauncher.define_method(:run!) { { "collector" => "killed" } } # nothing reported
    AgentLauncher.singleton_class.define_method(:available?) { true }
    perform_enqueued_jobs do
      post api_project_manifest_series_index_path(@project.public_id, manifest.id), headers: headers, as: :json
    end
    series = Experiments::Series.find_by!(public_id: body.dig("series", "id"))
    assert_equal "finished", series.reload.state, series.error
    assert_equal %w[failed failed], series.runs.map(&:state), "both runs started (no reservation conflict) and failed"
    assert Resources::Reservation.where(held_by: series.runs.map { |r| "run:#{r.public_id}" }, state: "active").none?
  ensure
    AgentLauncher.define_method(:run!, original) if original
    AgentLauncher.singleton_class.send(:remove_method, :available?) rescue nil
  end

  test "one series at a time per manifest; a missing agent binary is refused up front; cancel stops it" do
    manifest = accepted_manifest
    AgentLauncher.singleton_class.define_method(:available?) { false }
    post api_project_manifest_series_index_path(@project.public_id, manifest.id), headers: headers, as: :json
    assert_response :unprocessable_entity
    assert_equal "agent_unavailable", body["error"]

    AgentLauncher.singleton_class.define_method(:available?) { true }
    post api_project_manifest_series_index_path(@project.public_id, manifest.id), headers: headers, as: :json # enqueued, not performed
    assert_response :created
    id = body.dig("series", "id")
    post api_project_manifest_series_index_path(@project.public_id, manifest.id), headers: headers, as: :json
    assert_response :conflict

    post api_project_series_cancel_path(@project.public_id, id), headers: headers, as: :json
    assert_equal "cancelled", body.dig("series", "state")
    get api_project_manifest_series_index_path(@project.public_id, manifest.id), headers: headers
    assert_equal [ "cancelled" ], body["series"].map { |s| s["state"] }
  ensure
    AgentLauncher.singleton_class.send(:remove_method, :available?) rescue nil
  end
end
