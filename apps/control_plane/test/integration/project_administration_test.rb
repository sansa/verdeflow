require "test_helper"

# Project creation and member management (#91): browser-session only, audited,
# denied without disclosure for non-maintainers, and a project always keeps at
# least one project_maintainer.
class ProjectAdministrationTest < ActionDispatch::IntegrationTest
  include ActiveSupport::Testing::TimeHelpers
  PASSWORD = "a-very-long-secret".freeze

  setup do
    @maintainer = User.create!(email_address: "admin-maintainer@example.test", password: PASSWORD)
    @researcher = User.create!(email_address: "admin-researcher@example.test", password: PASSWORD)
    @newcomer = User.create!(email_address: "admin-newcomer@example.test", password: PASSWORD)
    @operator = User.create!(email_address: "admin-operator@example.test", password: PASSWORD, lab_operator: true)
    @outsider = User.create!(email_address: "admin-outsider@example.test", password: PASSWORD)
    @project = Project.create!(name: "Admin lab")
    @maintainer_membership = Membership.create!(user: @maintainer, project: @project, role: "project_maintainer")
    @researcher_membership = Membership.create!(user: @researcher, project: @project, role: "researcher")
    Membership.create!(user: @outsider, project: Project.create!(name: "Elsewhere"), role: "project_maintainer")
  end

  def body = JSON.parse(response.body)

  def sign_in(user)
    get api_csrf_path
    @csrf = body.fetch("csrf_token")
    post api_session_path, params: { email_address: user.email_address, password: PASSWORD },
      headers: { "X-CSRF-Token" => @csrf }, as: :json
    assert_response :created
  end

  def csrf = { "X-CSRF-Token" => @csrf }
  def members_path = api_project_memberships_path(@project.public_id)
  def member_path(membership) = api_project_membership_path(@project.public_id, membership)

  test "a signed-in user creates a project and becomes its maintainer" do
    sign_in(@researcher)
    post api_projects_path, params: { name: "  Pi DC lab  " }, headers: csrf, as: :json
    assert_response :created
    assert_equal "Pi DC lab", body.dig("project", "name")
    assert_equal "project_maintainer", body.dig("project", "role")
    assert body.dig("project", "can_manage_members")

    project = Project.find_by!(public_id: body.dig("project", "id"))
    assert_equal "project_maintainer", Membership.find_by!(user: @researcher, project: project).role
    assert AuditEvent.exists?(action: "project:create", project: project, actor: @researcher)

    get api_projects_path
    assert_includes body["projects"].map { |p| [ p["name"], p["role"] ] }, [ "Pi DC lab", "project_maintainer" ]
  end

  test "the projects list reports each project's activity" do
    plan = Experiments::Plan.create!(project: @project, title: "Plan", created_by_id: @maintainer.id)
    manifest = plan.manifests.create!(revision: 1, schema_version: "0.1.0", content: { "schema_version" => "0.1.0" })
    manifest.accept!
    travel_to(2.hours.ago) { manifest.start_repetition!(index: 1).update_columns(state: "finished") }
    manifest.start_repetition!(index: 2).update_columns(state: "failed")
    manifest.start_repetition!(index: 3) # pending: in progress
    Experiments::Plan.create!(project: @project, title: "Second")

    sign_in(@researcher)
    get api_projects_path
    activity = body["projects"].find { |p| p["name"] == "Admin lab" }["activity"]
    assert_equal({ "plans" => 2, "runs" => 3, "active_runs" => 1, "members" => 2 },
      activity.slice("plans", "runs", "active_runs", "members"))
    assert_equal "pending", activity["last_run_state"]

    sign_in(@outsider)
    get api_projects_path
    assert_equal({ "plans" => 0, "runs" => 0, "active_runs" => 0, "members" => 1, "last_run_state" => nil, "last_run_at" => nil },
      body["projects"].sole["activity"])
  end

  test "a blank project name is rejected and creates nothing" do
    sign_in(@researcher)
    assert_no_difference -> { Project.count } do
      post api_projects_path, params: { name: "   " }, headers: csrf, as: :json
    end
    assert_response :bad_request
    assert_equal "missing_parameter", body["error"]
  end

  test "a personal token cannot create a project" do
    _, secret = PersonalAccessToken.issue!(user: @maintainer, project: @project, name: "CLI",
      scopes: %w[experiments:write], expires_at: 1.day.from_now)
    assert_no_difference -> { Project.count } do
      post api_projects_path, params: { name: "Token lab" }, headers: { "Authorization" => "Bearer #{secret}" }, as: :json
    end
    assert_response :forbidden
    assert_equal "browser_session_required", body["error"]
  end

  test "project show reports the caller's role and whether they manage members" do
    sign_in(@researcher)
    get api_project_path(@project.public_id)
    assert_equal "researcher", body.dig("project", "role")
    assert_equal false, body.dig("project", "can_manage_members")
  end

  test "a maintainer lists, adds, changes, and removes members, each audited" do
    sign_in(@maintainer)
    get members_path
    assert_response :success
    assert_equal %w[admin-maintainer@example.test admin-researcher@example.test], body["memberships"].map { |m| m["email_address"] }
    assert body["memberships"].first["you"]
    assert_includes body["roles"], "viewer"

    post members_path, params: { email_address: " Admin-Newcomer@Example.test ", role: "viewer" }, headers: csrf, as: :json
    assert_response :created
    added = Membership.find(body.dig("membership", "id"))
    assert_equal [ @newcomer, "viewer" ], [ added.user, added.role ]

    patch member_path(added), params: { role: "researcher" }, headers: csrf, as: :json
    assert_response :success
    assert_equal "researcher", added.reload.role

    delete member_path(added), headers: csrf
    assert_response :no_content
    assert_not Membership.exists?(added.id)

    actions = AuditEvent.where(project: @project, actor: @maintainer).pluck(:action)
    assert_includes actions, "membership:create"
    assert_includes actions, "membership:update"
    assert_includes actions, "membership:destroy"
  end

  test "an unknown email or an existing member is refused without creating anything" do
    sign_in(@maintainer)
    assert_no_difference -> { User.count + Membership.count } do
      post members_path, params: { email_address: "nobody@example.test", role: "viewer" }, headers: csrf, as: :json
      assert_response :not_found
      assert_equal "user_not_found", body["error"]

      post members_path, params: { email_address: @researcher.email_address, role: "viewer" }, headers: csrf, as: :json
      assert_response :unprocessable_entity
      assert_equal "already_member", body["error"]
    end
  end

  test "lab_operator is granted only to an approved lab operator" do
    sign_in(@maintainer)
    post members_path, params: { email_address: @newcomer.email_address, role: "lab_operator" }, headers: csrf, as: :json
    assert_response :unprocessable_entity

    post members_path, params: { email_address: @operator.email_address, role: "lab_operator" }, headers: csrf, as: :json
    assert_response :created
    assert body.dig("membership", "lab_operator_approved")
  end

  test "the last maintainer cannot be removed or demoted" do
    sign_in(@maintainer)
    delete member_path(@maintainer_membership), headers: csrf
    assert_response :unprocessable_entity
    assert_equal "last_maintainer", body["error"]

    patch member_path(@maintainer_membership), params: { role: "researcher" }, headers: csrf, as: :json
    assert_response :unprocessable_entity
    assert_equal "project_maintainer", @maintainer_membership.reload.role

    patch member_path(@researcher_membership), params: { role: "project_maintainer" }, headers: csrf, as: :json
    assert_response :success
    patch member_path(@maintainer_membership), params: { role: "researcher" }, headers: csrf, as: :json
    assert_response :success, "with a second maintainer the first may step down"
  end

  test "a researcher, an outsider, and a personal token cannot manage members" do
    sign_in(@researcher)
    get members_path
    assert_response :not_found
    post members_path, params: { email_address: @newcomer.email_address, role: "viewer" }, headers: csrf, as: :json
    assert_response :not_found
    delete member_path(@maintainer_membership), headers: csrf
    assert_response :not_found

    sign_in(@outsider)
    get members_path
    assert_response :not_found

    _, secret = PersonalAccessToken.issue!(user: @maintainer, project: @project, name: "CLI",
      scopes: %w[experiments:read], expires_at: 1.day.from_now)
    get members_path, headers: { "Authorization" => "Bearer #{secret}" }
    assert_response :forbidden
    assert_equal 2, @project.memberships.count
  end

  test "a system admin manages members of a project they do not belong to" do
    admin = User.create!(email_address: "admin-system@example.test", password: PASSWORD, system_admin: true)
    sign_in(admin)
    post members_path, params: { email_address: @newcomer.email_address, role: "viewer" }, headers: csrf, as: :json
    assert_response :created
  end
end
