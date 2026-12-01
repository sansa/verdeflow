require "test_helper"

# Agent-side real measurement (#85): a collector agent fetches its spec, then
# uploads samples; the control plane seals them and recomputes the result
# server-side. AnalysisRunner (the Python worker) is stubbed here.
class AgentMeasurementTest < ActionDispatch::IntegrationTest
  CAPABILITY = {
    "measurement_class" => "software_estimated", "observable" => "energy_counter", "boundary" => "component_rapl",
    "clock" => { "source" => "host_utc", "alignable" => true },
    "channels" => [ { "id" => "rapl-package", "quantity" => "energy", "unit" => "J" } ],
    "counter" => { "reset_tolerance" => 0 }
  }.freeze
  CHANNEL = "reg:channel/package-0".freeze
  COLLECTOR = "reg:host/linux-01".freeze
  TARGET = "reg:host/sut-01".freeze

  setup do
    @researcher = User.create!(email_address: "agentmeas@example.test", password: "a-very-long-secret")
    @project = Project.create!(name: "Agent measurement lab")
    Membership.create!(user: @researcher, project: @project, role: "researcher")
    _, @write = PersonalAccessToken.issue!(user: @researcher, project: @project, name: "CLI",
      scopes: %w[experiments:read experiments:write], expires_at: 1.day.from_now)

    host = Resources::Host.create!(resource_id: COLLECTOR, role: "collector", state: "available")
    instrument = Resources::Instrument.create!(resource_id: "reg:instrument/rapl-cpu", host: host, model: "Intel RAPL")
    channel = Resources::Channel.create!(resource_id: CHANNEL, instrument: instrument, capability: CAPABILITY)
    channel.transition_to!(:commissioning)
    channel.transition_to!(:available)

    @manifest = accepted_manifest
    start_run
  end

  def body = JSON.parse(response.body)
  def attempt = Experiments::Attempt.find_by!(public_id: @attempt_id)

  def accepted_manifest(with_target: false)
    content = {
      "method" => { "measurement_window_s" => 2 },
      "measurement" => { "instruments" => [ { "kind" => "rapl", "resource_id" => CHANNEL,
        "config" => { "zone_path" => "/sys/class/powercap/intel-rapl:0" } } ] },
      "resources" => { "collector_host" => COLLECTOR }.merge(with_target ? { "target" => TARGET } : {})
    }
    manifest = Experiments::Plan.create!(project: @project, title: "Plan", created_by_id: @researcher.id)
      .manifests.create!(revision: 1, schema_version: "0.1.0", content: content)
    manifest.accept!
    manifest
  end

  def start_run
    post api_project_manifest_runs_path(@project.public_id, @manifest.id),
      headers: { "Authorization" => "Bearer #{@write}" }, as: :json
    @run_id = body.dig("run", "public_id")
    @attempt_id = body.dig("attempt", "public_id")
    @collector_secret = body["grants"].find { |g| g["role"] == "collector" }["secret"]
    @target_secret = body["grants"].find { |g| g["role"] == "target" }&.dig("secret")
  end

  def report(operation, secret: @collector_secret, machine: COLLECTOR)
    post api_agent_attempt_events_path(@attempt_id), params: { machine_identity: machine, operation: operation },
      headers: { "Authorization" => "Bearer #{secret}" }, as: :json
  end

  def fetch_spec(secret: @collector_secret, machine: COLLECTOR)
    get api_agent_attempt_measurement_spec_path(@attempt_id), params: { machine_identity: machine },
      headers: { "Authorization" => "Bearer #{secret}" }
  end

  def upload(measurement = measurement_output, secret: @collector_secret, machine: COLLECTOR)
    post api_agent_attempt_measurements_path(@attempt_id),
      params: { machine_identity: machine, measurement: measurement },
      headers: { "Authorization" => "Bearer #{secret}" }, as: :json
  end

  def canonical(stream_overrides = {})
    { "schema_version" => "0.1.0",
      "stream" => CAPABILITY.slice("measurement_class", "observable", "boundary", "clock", "channels", "counter")
        .merge("t0_utc" => "2026-12-01T00:00:00Z",
          "source" => { "adapter" => "RaplSource", "adapter_version" => "0.1.0", "channel_ref" => CHANNEL })
        .merge(stream_overrides),
      "samples" => [
        { "t" => 0.0, "channel" => "rapl-package", "quantity" => "energy", "value" => 100.0, "unit" => "J", "quality" => "ok" },
        { "t" => 2.0, "channel" => "rapl-package", "quantity" => "energy", "value" => 106.0, "unit" => "J", "quality" => "ok" }
      ] }
  end

  def measurement_output(stream_overrides = {})
    { "canonical_samples" => canonical(stream_overrides), "raw" => [ { "t" => 0.0, "value" => 100_000_000 } ],
      "acquisition" => { "outcome" => "partial", "flags" => [ "missing_samples" ], "failure" => nil },
      # a result computed on the agent's host: the control plane ignores it
      "result" => { "measurement_outcome" => "valid", "measurement_class" => "hardware_measured", "gross_energy_j" => 9999 } }
  end

  def analysis_document(run_id, attempt_id, digest)
    { "schema_version" => "0.1.0", "protocol_version" => "v0.1", "measurement_outcome" => "valid",
      "measurement_class" => "software_estimated", "observable" => "energy_counter", "boundary" => "component_rapl",
      "gross_energy_j" => 6.0, "coverage" => { "known" => true, "fraction" => 1.0 },
      "provenance" => { "run_id" => run_id, "attempt_id" => attempt_id, "canonical_artifact_digest" => digest,
        "adapter" => "RaplSource", "adapter_version" => "0.1.0",
        "analysis_method" => "energy-v0.1", "analysis_version" => "0.1.0" } }
  end

  # Minitest 6 removed #stub, so swap the class method and restore it.
  def with_analysis(callable = nil)
    calls = []
    callable ||= ->(bytes, **kw) { analysis_document(kw[:run_id], kw[:attempt_id], kw[:canonical_artifact_digest]) }
    original = AnalysisRunner.method(:run)
    AnalysisRunner.singleton_class.send(:define_method, :run) do |bytes, **kw|
      calls << [ bytes, kw ]
      callable.call(bytes, **kw)
    end
    yield calls
  ensure
    AnalysisRunner.singleton_class.send(:define_method, :run, original)
  end

  test "the collector fetches its measurement spec for the commissioned channel" do
    fetch_spec
    assert_response :success
    assert_equal "rapl", body["source"]
    assert_equal 2, body["window_s"]
    assert_equal CHANNEL, body["channel_ref"]
    assert_equal @attempt_id, body["attempt_id"]
    assert_equal "/sys/class/powercap/intel-rapl:0", body.dig("config", "zone_path")
  end

  test "an upload is sealed, re-analyzed server-side, and finalizes the attempt" do
    report("prepare")
    report("start")
    with_analysis do |calls|
      upload
      assert_response :created

      canonical_artifact = Experiments::Artifact.find_by!(kind: "canonical_samples", attempt: attempt)
      assert canonical_artifact.sealed?
      bytes, kw = calls.sole
      assert_equal Digest::SHA256.hexdigest(bytes), canonical_artifact.sha256, "analysis reads the sealed bytes"
      assert_equal bytes, EvidenceStore.read(canonical_artifact.storage_key), "the sealed samples are retained"
      assert_equal "sha256:#{canonical_artifact.sha256}", kw[:canonical_artifact_digest]
      assert_equal 2, kw[:window_s]
      assert_equal "partial", kw[:acquisition]["outcome"], "the collector's verdict reaches the analysis"
      assert Experiments::Artifact.find_by!(kind: "native_samples", attempt: attempt).sealed?
    end

    result = Experiments::Result.find_by!(attempt: attempt)
    assert_equal "software_estimated", result.measurement_class, "the agent's own result is not trusted"
    assert_in_delta 6.0, result.gross_energy_j
    assert_equal "RaplSource", result.document.dig("provenance", "adapter")
    assert_equal "succeeded", attempt.state
    assert_equal "finished", attempt.run.state
    assert_equal "released", Resources::Reservation.find_by!(held_by: "run:#{@run_id}").state
    assert_equal "valid", body.dig("result", "measurement_outcome")
  end

  test "re-uploading after finalize is idempotent" do
    report("prepare")
    report("start")
    with_analysis do |calls|
      upload
      first = body.dig("result", "public_id")
      upload
      assert_response :success
      assert_equal first, body.dig("result", "public_id")
      assert_equal 1, calls.size
    end
  end

  test "a stream that does not match the commissioned capability is refused" do
    report("prepare")
    report("start")
    with_analysis do |calls|
      upload(measurement_output("measurement_class" => "hardware_measured"))
      assert_response :unprocessable_entity
      assert_equal "capability_mismatch", body["error"]
      assert_empty calls
    end
    assert_equal "running", attempt.state
    assert_equal 0, Experiments::Result.where(attempt_id: attempt.id).count
  end

  test "a stream for another channel is refused" do
    report("prepare")
    report("start")
    upload(measurement_output("source" => { "adapter" => "RaplSource", "channel_ref" => "reg:channel/other" }))
    assert_response :unprocessable_entity
    assert_equal "channel_mismatch", body["error"]
  end

  test "an upload before start is refused" do
    upload
    assert_response :unprocessable_entity
    assert_equal "attempt_not_running", body["error"]
  end

  test "a target grant cannot fetch the spec or upload a measurement" do
    Resources::Reservation.where(state: "active").find_each(&:release!)
    @manifest = accepted_manifest(with_target: true)
    start_run
    fetch_spec(secret: @target_secret, machine: TARGET)
    assert_response :forbidden
    report("prepare", secret: @target_secret, machine: TARGET)
    report("prepare")
    report("start")
    upload(secret: @target_secret, machine: TARGET)
    assert_response :forbidden
    assert_equal "running", attempt.state
  end

  test "a wrong machine is refused" do
    report("prepare")
    report("start")
    upload(machine: "reg:host/evil")
    assert_response :forbidden
    assert_equal "machine_mismatch", body["error"]
  end

  test "a fenced grant yields no result" do
    report("prepare")
    report("start")
    Resources::Reservation.find_by!(held_by: "run:#{@run_id}").acquire_lease!(ttl: 1.hour)
    with_analysis do |calls|
      upload
      assert_response :conflict
      assert_equal "lease_fenced", body["error"]
      assert_empty calls
    end
    assert_equal "running", attempt.state
    assert_equal 0, Experiments::Result.where(attempt_id: attempt.id).count
  end

  test "an expired grant yields no result" do
    report("prepare")
    report("start")
    Resources::AttemptGrant.where(attempt_ref: @attempt_id).update_all(expires_at: 1.minute.ago)
    upload
    assert_response :forbidden
    assert_equal "grant_expired", body["error"]
    assert_equal 0, Experiments::Result.where(attempt_id: attempt.id).count
  end

  test "an analysis failure seals nothing and leaves the attempt running" do
    report("prepare")
    report("start")
    with_analysis(->(*, **) { raise AnalysisRunner::AnalysisError, "boom" }) do
      upload
      assert_response :service_unavailable
      assert_equal "analysis_failed", body["error"]
    end
    assert_equal "running", attempt.state
    assert_equal 0, Experiments::Artifact.where(attempt: attempt).count
  end
end
