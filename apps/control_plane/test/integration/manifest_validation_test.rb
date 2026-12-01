require "test_helper"

# Manifests are validated against the schema contract on submission (#105):
# layer 1 (manifest.schema.json, "spine light") and layer 2 (each instrument's
# config against its registered plugin schema). Nothing invalid is stored or
# accepted.
class ManifestValidationTest < ActionDispatch::IntegrationTest
  setup do
    researcher = User.create!(email_address: "mv@example.test", password: "a-very-long-secret")
    @project = Project.create!(name: "Validation lab")
    Membership.create!(user: researcher, project: @project, role: "researcher")
    _, @token = PersonalAccessToken.issue!(user: researcher, project: @project, name: "CLI",
      scopes: %w[experiments:read experiments:write], expires_at: 1.day.from_now)
    @plan = Experiments::Plan.create!(project: @project, title: "Plan", created_by_id: researcher.id)
  end

  def body = JSON.parse(response.body)
  def headers = { "Authorization" => "Bearer #{@token}" }

  def manifest(instrument, **extra)
    { "schema_version" => "0.1.0", "method" => { "measurement_window_s" => 5 },
      "measurement" => { "instruments" => [ instrument ] } }.merge(extra.transform_keys(&:to_s))
  end

  def submit(content)
    post api_project_manifests_path(@project.public_id),
      params: { plan_id: @plan.public_id, schema_version: "0.1.0", content: content }, headers: headers, as: :json
  end

  def paths = body["errors"].map { |e| e["path"] }

  UI_MANIFESTS = {
    "rapl" => { "kind" => "rapl", "schema_version" => "1.1.0", "config" => { "zone_path" => "/sys/class/powercap/intel-rapl:0" } },
    "utilization_tdp" => { "kind" => "utilization_tdp", "schema_version" => "1.0.0", "config" => { "tdp_w" => 28, "workers" => 2 } },
    "codecarbon" => { "kind" => "codecarbon", "schema_version" => "1.0.0", "config" => { "country_iso_code" => "USA" } },
    "simulated" => { "kind" => "simulated", "schema_version" => "1.0.0", "config" => { "power_w" => 12 } },
    "ina260" => { "kind" => "ina260", "schema_version" => "1.0.0", "resource_id" => "reg:channel/pi5-dc-main",
                  "config" => { "sample_rate_hz" => 100, "averaging" => 4 } }
  }.freeze

  UI_MANIFESTS.each do |kind, instrument|
    test "a valid #{kind} manifest is accepted" do
      submit(manifest(instrument, resources: { "collector_host" => "reg:host/pi5" }))
      assert_response :created, body.inspect
    end
  end

  test "an unknown top-level field is refused and nothing is stored" do
    assert_no_difference -> { Experiments::Manifest.count } do
      submit(manifest(UI_MANIFESTS["simulated"], extra_field: true))
    end
    assert_response :unprocessable_entity
    assert_equal "invalid_manifest", body["error"]
    assert_equal [ "/extra_field" ], paths
  end

  test "an unknown instrument kind or version is refused with the known versions" do
    submit(manifest({ "kind" => "mystery_meter", "schema_version" => "1.0.0", "config" => {} }))
    assert_equal [ "/measurement/instruments/0" ], paths
    assert_match(/not registered \(unknown instrument kind\)/, body["errors"].first["message"])

    submit(manifest({ "kind" => "rapl", "schema_version" => "9.0.0", "config" => {} }))
    assert_match(/known versions: 1\.0\.0, 1\.1\.0/, body["errors"].first["message"])
  end

  test "a plugin config is validated against its plugin schema" do
    submit(manifest({ "kind" => "rapl", "schema_version" => "1.1.0", "config" => { "zone_path" => "/etc/passwd" } }))
    assert_response :unprocessable_entity
    assert_equal [ "/measurement/instruments/0/config/zone_path" ], paths

    submit(manifest({ "kind" => "ina260", "schema_version" => "1.0.0", "resource_id" => "reg:channel/x",
                      "config" => { "sample_rate_hz" => 100, "address" => 64 } }))
    assert_equal [ "/measurement/instruments/0/config/address" ], paths, "a manifest cannot set device settings"

    submit(manifest({ "kind" => "utilization_tdp", "schema_version" => "1.0.0", "config" => {} }))
    assert_includes paths, "/measurement/instruments/0/config"
  end

  test "an instrument without a version, or a document without measurement, is refused" do
    submit(manifest({ "kind" => "rapl", "config" => {} }))
    assert_includes paths, "/measurement/instruments/0"

    submit({ "schema_version" => "0.1.0", "method" => { "measurement_window_s" => 5 } })
    assert_response :unprocessable_entity
    assert_includes paths, ""
  end

  test "identity fields must match the manifest record" do
    submit(manifest(UI_MANIFESTS["simulated"], plan_id: "00000000-0000-0000-0000-000000000000"))
    assert_equal [ "/plan_id" ], paths
  end

  test "an invalid update is refused and the content is unchanged" do
    submit(manifest(UI_MANIFESTS["simulated"]))
    id = body.dig("manifest", "id")
    patch api_project_manifest_path(@project.public_id, id),
      params: { content: manifest({ "kind" => "simulated", "schema_version" => "1.0.0", "config" => { "power_w" => -1 } }) },
      headers: headers, as: :json
    assert_response :unprocessable_entity
    assert_equal [ "/measurement/instruments/0/config/power_w" ], paths
    assert_equal 12, Experiments::Manifest.find(id).content.dig("measurement", "instruments", 0, "config", "power_w")
  end

  test "an invalid draft stored before validation cannot be accepted" do
    legacy = @plan.manifests.create!(revision: 1, schema_version: "0.1.0", content: { "x" => 1 })
    post accept_api_project_manifest_path(@project.public_id, legacy.id), headers: headers, as: :json
    assert_response :unprocessable_entity
    assert_equal "invalid_manifest", body["error"]
    assert_equal "draft", legacy.reload.state
  end

  test "missing schemas fail loudly" do
    ManifestValidator.reset!
    previous = ENV["VERDEFLOW_SCHEMAS_DIR"]
    ENV["VERDEFLOW_SCHEMAS_DIR"] = "/nonexistent/schemas"
    assert_raises(ManifestValidator::SchemasMissing) { ManifestValidator.validate({}) }
  ensure
    previous.nil? ? ENV.delete("VERDEFLOW_SCHEMAS_DIR") : ENV["VERDEFLOW_SCHEMAS_DIR"] = previous
    ManifestValidator.reset!
  end
end
