require "test_helper"

class ProjectAccessTest < ActionDispatch::IntegrationTest
  setup do
    @user = User.create!(email_address: "researcher@example.test", password: "a-very-long-secret")
    @viewer = User.create!(email_address: "viewer@example.test", password: "a-very-long-secret")
    @first = Project.create!(name: "First lab")
    @second = Project.create!(name: "Second lab")
    Membership.create!(user: @user, project: @first, role: "researcher")
    Membership.create!(user: @user, project: @second, role: "researcher")
    Membership.create!(user: @viewer, project: @first, role: "viewer")
    @manifest = Experiments::Plan.create!(project: @first, title: "Baseline", created_by_id: @user.id)
      .manifests.create!(revision: 1, schema_version: "0.1", content: { "source" => "abc" })
    @manifest.accept!
    @run = @manifest.start_repetition!(index: 1)
    @artifact = @run.artifacts.create!(kind: "trace", expected_bytes: 16,
      expected_sha256: "a" * 64, storage_key: "artifacts/legacy-fixture")
  end

  test "project-scoped token cannot read or write through a different project URL" do
    _, secret = PersonalAccessToken.issue!(user: @user, project: @first, name: "CLI",
      scopes: %w[experiments:read experiments:write artifacts:read], expires_at: 1.day.from_now)
    headers = { "Authorization" => "Bearer #{secret}" }

    get api_project_manifest_path(@first.public_id, @manifest.id), headers: headers
    assert_response :success
    get api_project_run_path(@first.public_id, @run.public_id), headers: headers
    assert_response :success
    get api_project_artifact_path(@first.public_id, @artifact.public_id), headers: headers
    assert_response :success

    get api_project_manifest_path(@second.public_id, @manifest.id), headers: headers
    assert_response :not_found
    patch api_project_manifest_path(@second.public_id, @manifest.id),
      params: { schema_version: "0.2" }, headers: headers, as: :json
    assert_response :not_found
    get api_project_run_path(@second.public_id, @run.public_id), headers: headers
    assert_response :not_found
    patch api_project_run_path(@second.public_id, @run.public_id),
      params: { state: "cancelled" }, headers: headers, as: :json
    assert_response :not_found
    get api_project_artifact_path(@second.public_id, @artifact.public_id), headers: headers
    assert_response :not_found
    assert_equal "pending", @run.reload.state
    assert_equal "0.1", @manifest.reload.schema_version
    assert_operator AuditEvent.where(actor: @user, project: @second, outcome: "denied").count, :>=, 5
  end

  test "viewer cannot mutate a manifest and revoked token cannot authenticate" do
    _, secret = PersonalAccessToken.issue!(user: @viewer, project: @first, name: "Viewer",
      scopes: %w[experiments:read], expires_at: 1.day.from_now)
    headers = { "Authorization" => "Bearer #{secret}" }
    patch api_project_manifest_path(@first.public_id, @manifest.id),
      params: { schema_version: "0.2" }, headers: headers, as: :json
    assert_response :not_found

    PersonalAccessToken.find_by!(name: "Viewer").revoke!
    get api_project_manifest_path(@first.public_id, @manifest.id), headers: headers
    assert_response :unauthorized
  end

  test "browser session is revocable and token issuance returns its secret once" do
    get api_csrf_path
    csrf = JSON.parse(response.body).fetch("csrf_token")
    post api_session_path, params: { email_address: @user.email_address, password: "a-very-long-secret" },
      headers: { "X-CSRF-Token" => csrf }, as: :json
    assert_response :created

    post api_project_personal_access_tokens_path(@first.public_id),
      params: { name: "Research CLI", scopes: %w[experiments:read], expires_at: 1.day.from_now.iso8601 },
      headers: { "X-CSRF-Token" => csrf }, as: :json
    assert_response :created
    token = JSON.parse(response.body)
    assert token.fetch("secret").start_with?("vfpat_")
    assert_not_includes token.fetch("token").keys, "secret"
    assert_not_includes PersonalAccessToken.find_by!(name: "Research CLI").attributes.values, token.fetch("secret")

    Session.where(user: @user).delete_all
    get api_project_path(@first.public_id)
    assert_response :unauthorized
  end

  test "browser writes require CSRF but bearer requests do not" do
    previous = Api::BaseController.allow_forgery_protection
    Api::BaseController.allow_forgery_protection = true

    post api_session_path, params: { email_address: @user.email_address, password: "a-very-long-secret" }, as: :json
    assert_response :forbidden

    get api_csrf_path
    csrf = JSON.parse(response.body).fetch("csrf_token")
    post api_session_path, params: { email_address: @user.email_address, password: "a-very-long-secret" },
      headers: { "X-CSRF-Token" => csrf }, as: :json
    assert_response :created

    _, secret = PersonalAccessToken.issue!(user: @user, project: @first, name: "CLI",
      scopes: %w[experiments:write], expires_at: 1.day.from_now)
    patch api_project_run_path(@first.public_id, @run.public_id), params: { state: "cancelled" },
      headers: { "Authorization" => "Bearer #{secret}" }, as: :json
    assert_response :success
    assert_equal "cancelled", @run.reload.state
  ensure
    Api::BaseController.allow_forgery_protection = previous
  end
end
