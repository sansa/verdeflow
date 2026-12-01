require "test_helper"

# Researcher ownership (#91): a researcher changes only plans they created
# (their manifests, runs, artifacts, and results); project maintainers and
# system admins change any plan; plans without a recorded creator are
# maintainer-only. Refusals are 403 not_plan_owner and audited.
class PlanOwnershipTest < ActionDispatch::IntegrationTest
  PASSWORD = "a-very-long-secret".freeze

  setup do
    @project = Project.create!(name: "Ownership lab")
    @alice = researcher("own-alice@example.test")
    @bob = researcher("own-bob@example.test")
    @maintainer = User.create!(email_address: "own-maintainer@example.test", password: PASSWORD)
    Membership.create!(user: @maintainer, project: @project, role: "project_maintainer")

    @alice_token = token_for(@alice)
    @bob_token = token_for(@bob)
    @maintainer_token = token_for(@maintainer)

    post api_project_plans_path(@project.public_id), params: { title: "Alice's plan" }, headers: auth(@alice_token), as: :json
    @plan = Experiments::Plan.find_by!(public_id: body.dig("plan", "id"))
    @manifest = @plan.manifests.create!(revision: 1, schema_version: "0.1.0", content: valid_content)
  end

  # A minimal manifest that passes the schema contract (#105).
  def valid_content(window_s: 5, power_w: 10)
    { "schema_version" => "0.1.0", "method" => { "measurement_window_s" => window_s },
      "measurement" => { "instruments" => [ { "kind" => "simulated", "schema_version" => "1.0.0",
                                              "config" => { "power_w" => power_w } } ] } }
  end

  def researcher(email)
    User.create!(email_address: email, password: PASSWORD).tap do |user|
      Membership.create!(user: user, project: @project, role: "researcher")
    end
  end

  def token_for(user)
    PersonalAccessToken.issue!(user: user, project: @project, name: "CLI",
      scopes: %w[experiments:read experiments:write artifacts:read], expires_at: 1.day.from_now).last
  end

  def auth(token) = { "Authorization" => "Bearer #{token}" }
  def body = JSON.parse(response.body)
  def pid = @project.public_id

  def start_run(token)
    @manifest.accept! unless @manifest.reload.state == "accepted"
    post api_project_manifest_runs_path(pid, @manifest.id), headers: auth(token), as: :json
  end

  def assert_not_owner
    assert_response :forbidden
    assert_equal "not_plan_owner", body["error"]
  end

  test "a created plan records its creator and tells each caller whether they may change it" do
    assert_equal @alice.id, @plan.created_by_id
    assert_equal "own-alice@example.test", body.dig("plan", "created_by")
    assert body.dig("plan", "can_write")

    get api_project_plan_path(pid, @plan.public_id), headers: auth(@bob_token)
    assert_equal "own-alice@example.test", body.dig("plan", "created_by")
    assert_equal false, body.dig("plan", "can_write")

    get api_project_plans_path(pid), headers: auth(@maintainer_token)
    assert_equal [ true ], body["plans"].map { |p| p["can_write"] }
  end

  test "another researcher cannot change the plan's manifests, audited" do
    post api_project_manifests_path(pid), params: { plan_id: @plan.public_id, schema_version: "0.1.0",
      content: valid_content(window_s: 9) }, headers: auth(@bob_token), as: :json
    assert_not_owner
    post accept_api_project_manifest_path(pid, @manifest.id), headers: auth(@bob_token), as: :json
    assert_not_owner
    patch api_project_manifest_path(pid, @manifest.id), params: { content: { "x" => 1 } }, headers: auth(@bob_token), as: :json
    assert_not_owner
    assert_equal "draft", @manifest.reload.state
    assert AuditEvent.exists?(action: "experiments:own", outcome: "denied", actor: @bob)
  end

  test "another researcher cannot start, execute, or cancel runs, nor add evidence or results" do
    start_run(@bob_token)
    assert_not_owner

    start_run(@alice_token)
    assert_response :created
    run_id = body.dig("run", "public_id")
    attempt_id = body.dig("attempt", "public_id")

    post execute_api_project_run_path(pid, run_id), headers: auth(@bob_token)
    assert_not_owner
    patch api_project_run_path(pid, run_id), params: { state: "cancelled" }, headers: auth(@bob_token), as: :json
    assert_not_owner
    post api_project_run_artifacts_path(pid, run_id), params: { kind: "native_samples", attempt_id: attempt_id,
      expected_bytes: 3, expected_sha256: "a" * 64 }, headers: auth(@bob_token), as: :json
    assert_not_owner
    post api_project_run_results_path(pid, run_id), params: { attempt_id: attempt_id, result: { "measurement_outcome" => "valid" } },
      headers: auth(@bob_token), as: :json
    assert_not_owner

    post api_project_run_artifacts_path(pid, run_id), params: { kind: "native_samples", attempt_id: attempt_id,
      expected_bytes: 3, expected_sha256: Digest::SHA256.hexdigest("abc") }, headers: auth(@alice_token), as: :json
    assert_response :created
    artifact_id = body.dig("artifact", "public_id")
    post seal_api_project_artifact_path(pid, artifact_id), params: { byte_size: 3, sha256: Digest::SHA256.hexdigest("abc") },
      headers: auth(@bob_token), as: :json
    assert_not_owner

    assert_equal "active", Experiments::Run.find_by!(public_id: run_id).state
  end

  test "the owner and a maintainer change the plan" do
    start_run(@alice_token)
    assert_response :created
    run_id = body.dig("run", "public_id")
    patch api_project_run_path(pid, run_id), params: { state: "cancelled" }, headers: auth(@maintainer_token), as: :json
    assert_response :success

    post api_project_manifests_path(pid), params: { plan_id: @plan.public_id, schema_version: "0.1.0",
      content: valid_content(window_s: 7) }, headers: auth(@maintainer_token), as: :json
    assert_response :created
  end

  test "a plan without a recorded creator is maintainer-only" do
    legacy = Experiments::Plan.create!(project: @project, title: "Before ownership")
    content = valid_content(window_s: 3)

    post api_project_manifests_path(pid), params: { plan_id: legacy.public_id, schema_version: "0.1.0", content: content },
      headers: auth(@alice_token), as: :json
    assert_not_owner

    post api_project_manifests_path(pid), params: { plan_id: legacy.public_id, schema_version: "0.1.0", content: content },
      headers: auth(@maintainer_token), as: :json
    assert_response :created
  end

  test "any researcher may still create their own plans" do
    post api_project_plans_path(pid), params: { title: "Bob's plan" }, headers: auth(@bob_token), as: :json
    assert_response :created
    assert body.dig("plan", "can_write")
  end
end
