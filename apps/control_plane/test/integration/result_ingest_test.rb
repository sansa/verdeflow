require "test_helper"

class ResultIngestTest < ActionDispatch::IntegrationTest
  setup do
    @researcher = User.create!(email_address: "result-researcher@example.test", password: "a-very-long-secret")
    @viewer = User.create!(email_address: "result-viewer@example.test", password: "a-very-long-secret")
    @project = Project.create!(name: "Result lab")
    @other = Project.create!(name: "Other lab")
    Membership.create!(user: @researcher, project: @project, role: "researcher")
    Membership.create!(user: @researcher, project: @other, role: "researcher")
    Membership.create!(user: @viewer, project: @project, role: "viewer")

    manifest = Experiments::Plan.create!(project: @project, title: "Plan", created_by_id: @researcher.id)
      .manifests.create!(revision: 1, schema_version: "0.1.0", content: { "x" => 1 })
    manifest.accept!
    @run = manifest.start_repetition!(index: 1)
    @attempt = @run.start_attempt!

    _, @write = PersonalAccessToken.issue!(user: @researcher, project: @project, name: "CLI",
      scopes: %w[experiments:read experiments:write], expires_at: 1.day.from_now)
    _, @read = PersonalAccessToken.issue!(user: @viewer, project: @project, name: "Viewer",
      scopes: %w[experiments:read], expires_at: 1.day.from_now)
  end

  def write_headers = { "Authorization" => "Bearer #{@write}" }
  def body = JSON.parse(response.body)

  def doc(version: "0.1.0", gross: 100.0)
    {
      "schema_version" => "0.1.0", "protocol_version" => "v0.1",
      "measurement_outcome" => "valid", "measurement_class" => "simulated",
      "observable" => "power", "boundary" => "process_estimate", "gross_energy_j" => gross,
      "coverage" => { "known" => true, "fraction" => 1.0 },
      "provenance" => { "analysis_method" => "energy-v0.1", "analysis_version" => version }
    }
  end

  def ingest(document, headers: write_headers)
    post api_project_run_results_path(@project.public_id, @run.public_id),
      params: { attempt_id: @attempt.public_id, result: document }, headers: headers, as: :json
  end

  test "ingesting a result persists it bound to the attempt" do
    ingest(doc)
    assert_response :created
    assert_equal "simulated", body.dig("result", "measurement_class")
    assert_equal @attempt.public_id, body.dig("result", "attempt_id")
    assert_equal 100.0, body.dig("result", "gross_energy_j")
    assert_equal({ "known" => true, "fraction" => 1.0 }, body.dig("result", "coverage"))
  end

  test "re-ingesting the same result is idempotent and a conflicting version is rejected" do
    ingest(doc(gross: 100.0))
    assert_response :created
    first_id = body.dig("result", "public_id")

    ingest(doc(gross: 100.0))
    assert_response :ok
    assert_equal first_id, body.dig("result", "public_id")

    ingest(doc(gross: 999.0))  # same version, different document
    assert_response :conflict
    assert_equal "result_version_exists", body["error"]
  end

  test "the results list carries the document's power, window, and quality flags" do
    ingest(doc.merge("mean_power_w" => 20.0, "window" => { "duration_s" => 5.0 }, "quality_flags" => [ "clipped" ]))
    get api_project_run_results_path(@project.public_id, @run.public_id), headers: { "Authorization" => "Bearer #{@read}" }
    assert_equal [ 20.0, 5.0, [ "clipped" ] ], body["results"].sole.values_at("mean_power_w", "window_duration_s", "quality_flags")
  end

  test "a new analysis version is accepted and listed alongside the prior one" do
    ingest(doc(version: "0.1.0"))
    ingest(doc(version: "0.2.0"))
    get api_project_run_results_path(@project.public_id, @run.public_id), headers: { "Authorization" => "Bearer #{@read}" }
    assert_response :success
    assert_equal 2, body["results"].length
  end

  test "a read-only member cannot ingest results" do
    ingest(doc, headers: { "Authorization" => "Bearer #{@read}" })
    assert_response :not_found
    assert_equal 0, @run.results.count
  end

  test "another project's token cannot read this project's result" do
    ingest(doc)
    result_id = body.dig("result", "public_id")
    _, other = PersonalAccessToken.issue!(user: @researcher, project: @other, name: "Other",
      scopes: %w[experiments:read], expires_at: 1.day.from_now)
    get api_project_result_path(@other.public_id, result_id), headers: { "Authorization" => "Bearer #{other}" }
    assert_response :not_found
  end
end
