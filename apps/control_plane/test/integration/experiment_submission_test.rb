require "test_helper"

class ExperimentSubmissionTest < ActionDispatch::IntegrationTest
  setup do
    @researcher = User.create!(email_address: "submit-researcher@example.test", password: "a-very-long-secret")
    @viewer = User.create!(email_address: "submit-viewer@example.test", password: "a-very-long-secret")
    @project = Project.create!(name: "Submission lab")
    @other = Project.create!(name: "Other lab")
    Membership.create!(user: @researcher, project: @project, role: "researcher")
    Membership.create!(user: @researcher, project: @other, role: "researcher")
    Membership.create!(user: @viewer, project: @project, role: "viewer")

    _, @write_secret = PersonalAccessToken.issue!(user: @researcher, project: @project, name: "CLI",
      scopes: %w[experiments:read experiments:write], expires_at: 1.day.from_now)
    _, @read_secret = PersonalAccessToken.issue!(user: @viewer, project: @project, name: "Viewer CLI",
      scopes: %w[experiments:read], expires_at: 1.day.from_now)
  end

  def write_headers = { "Authorization" => "Bearer #{@write_secret}" }
  def read_headers = { "Authorization" => "Bearer #{@read_secret}" }
  def body = JSON.parse(response.body)

  # A minimal manifest that passes the schema contract (#105).
  def valid_content(window_s: 5, power_w: 10)
    { "schema_version" => "0.1.0", "method" => { "measurement_window_s" => window_s },
      "measurement" => { "instruments" => [ { "kind" => "simulated", "schema_version" => "1.0.0",
                                              "config" => { "power_w" => power_w } } ] } }
  end

  def create_accepted_manifest(content: valid_content)
    post api_project_plans_path(@project.public_id), params: { title: "Baseline" }, headers: write_headers, as: :json
    plan_id = body.dig("plan", "id")
    post api_project_manifests_path(@project.public_id),
      params: { plan_id: plan_id, schema_version: "0.1.0", content: content }, headers: write_headers, as: :json
    manifest_id = body.dig("manifest", "id")
    post accept_api_project_manifest_path(@project.public_id, manifest_id), headers: write_headers, as: :json
    manifest_id
  end

  test "full submission lifecycle returns stable run and attempt identifiers" do
    manifest_id = create_accepted_manifest
    assert_response :success
    assert_equal "accepted", body.dig("manifest", "state")

    post api_project_manifest_runs_path(@project.public_id, manifest_id), headers: write_headers, as: :json
    assert_response :created
    run_id = body.dig("run", "public_id")
    attempt_id = body.dig("attempt", "public_id")
    assert run_id.present?
    assert attempt_id.present?
    assert_equal 1, body.dig("attempt", "sequence")
    assert_equal "active", body.dig("run", "state")

    get api_project_run_path(@project.public_id, run_id), headers: read_headers
    assert_response :success
    assert_equal attempt_id, body.dig("run", "attempts", 0, "public_id")

    patch api_project_run_path(@project.public_id, run_id), params: { state: "cancelled" }, headers: write_headers, as: :json
    assert_response :success
    assert_equal "cancelled", body.dig("run", "state")
  end

  test "submission rejects an unsupported manifest schema version" do
    post api_project_plans_path(@project.public_id), params: { title: "Baseline" }, headers: write_headers, as: :json
    plan_id = body.dig("plan", "id")
    post api_project_manifests_path(@project.public_id),
      params: { plan_id: plan_id, schema_version: "9.9.9", content: { "x" => 1 } }, headers: write_headers, as: :json
    assert_response :unprocessable_entity
    assert_equal "unsupported_schema_version", body["error"]
  end

  test "repeated identical manifest submission is idempotent" do
    post api_project_plans_path(@project.public_id), params: { title: "Baseline" }, headers: write_headers, as: :json
    plan_id = body.dig("plan", "id")
    content = valid_content(window_s: 7)

    post api_project_manifests_path(@project.public_id),
      params: { plan_id: plan_id, schema_version: "0.1.0", content: content }, headers: write_headers, as: :json
    assert_response :created
    first_id = body.dig("manifest", "id")

    post api_project_manifests_path(@project.public_id),
      params: { plan_id: plan_id, schema_version: "0.1.0", content: content }, headers: write_headers, as: :json
    assert_response :ok
    assert_equal first_id, body.dig("manifest", "id")
    assert_equal 1, Experiments::Manifest.where(plan: Experiments::Plan.find_by!(public_id: plan_id)).count
  end

  test "repeated run start with the same repetition index is idempotent" do
    manifest_id = create_accepted_manifest

    post api_project_manifest_runs_path(@project.public_id, manifest_id),
      params: { repetition_index: 2 }, headers: write_headers, as: :json
    assert_response :created
    run_id = body.dig("run", "public_id")

    post api_project_manifest_runs_path(@project.public_id, manifest_id),
      params: { repetition_index: 2 }, headers: write_headers, as: :json
    assert_response :ok
    assert_equal run_id, body.dig("run", "public_id")
    assert_equal 1, Experiments::Run.joins(:manifest).where(experiments_manifests: { id: manifest_id }).count
  end

  test "starting a run requires an accepted manifest" do
    post api_project_plans_path(@project.public_id), params: { title: "Baseline" }, headers: write_headers, as: :json
    plan_id = body.dig("plan", "id")
    post api_project_manifests_path(@project.public_id),
      params: { plan_id: plan_id, schema_version: "0.1.0", content: valid_content }, headers: write_headers, as: :json
    draft_id = body.dig("manifest", "id")

    post api_project_manifest_runs_path(@project.public_id, draft_id), headers: write_headers, as: :json
    assert_response :unprocessable_entity
    assert_equal "manifest_not_accepted", body["error"]
  end

  test "missing required parameters are rejected" do
    post api_project_plans_path(@project.public_id), params: {}, headers: write_headers, as: :json
    assert_response :bad_request
    assert_equal "missing_parameter", body["error"]
  end

  test "a read-only member cannot submit" do
    post api_project_plans_path(@project.public_id), params: { title: "Nope" }, headers: read_headers, as: :json
    assert_response :not_found
    assert_equal 0, Experiments::Plan.where(project: @project).count
  end

  test "plans listing is project scoped and paginated" do
    3.times { |i| Experiments::Plan.create!(project: @project, title: "Plan #{i}") }
    Experiments::Plan.create!(project: @other, title: "Hidden")

    get api_project_plans_path(@project.public_id), params: { per_page: 2, page: 1 }, headers: read_headers
    assert_response :success
    assert_equal 2, body["plans"].length
    assert_equal({ "page" => 1, "per_page" => 2, "total" => 3 }, body["pagination"])
  end

  test "another project's token cannot submit through this project" do
    _, other_secret = PersonalAccessToken.issue!(user: @researcher, project: @other, name: "Other",
      scopes: %w[experiments:write], expires_at: 1.day.from_now)
    post api_project_plans_path(@project.public_id), params: { title: "Cross" },
      headers: { "Authorization" => "Bearer #{other_secret}" }, as: :json
    assert_response :not_found
  end
end
