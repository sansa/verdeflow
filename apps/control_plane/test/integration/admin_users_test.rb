require "test_helper"

# Installation administration of accounts (#91): system admins list accounts,
# set the lab_operator / system_admin flags, and disable or re-enable accounts.
class AdminUsersTest < ActionDispatch::IntegrationTest
  PASSWORD = "a-very-long-secret".freeze

  setup do
    @previous_adapter = ActiveJob::Base.queue_adapter
    ActiveJob::Base.queue_adapter = :test
    @admin = User.create!(email_address: "adm-admin@example.test", password: PASSWORD, system_admin: true)
    @user = User.create!(email_address: "adm-user@example.test", password: PASSWORD)
    @operator = User.create!(email_address: "adm-operator@example.test", password: PASSWORD, lab_operator: true)
    @project = Project.create!(name: "Admin users lab")
    Membership.create!(user: @user, project: @project, role: "researcher")
    Membership.create!(user: @operator, project: @project, role: "lab_operator")
  end

  teardown do
    ActiveJob::Base.queue_adapter = @previous_adapter
  end

  def body = JSON.parse(response.body)

  def csrf
    get api_csrf_path
    { "X-CSRF-Token" => JSON.parse(response.body).fetch("csrf_token") }
  end

  def sign_in(user, password: PASSWORD)
    post api_session_path, params: { email_address: user.email_address, password: password }, headers: csrf, as: :json
  end

  def update(user, **attrs)
    patch api_admin_user_path(user), params: attrs, headers: csrf, as: :json
  end

  test "a system admin lists accounts with their flags and memberships" do
    sign_in(@admin)
    get api_admin_users_path
    assert_response :success
    row = body["users"].find { |u| u["email_address"] == "adm-operator@example.test" }
    assert_equal true, row["lab_operator"]
    assert_equal false, row["disabled"]
    assert_equal [ [ "Admin users lab", "lab_operator" ] ], row["memberships"].map { |m| [ m["project_name"], m["role"] ] }
    assert body["users"].find { |u| u["email_address"] == "adm-admin@example.test" }["you"]
  end

  test "a system admin approves a lab operator and grants system admin, audited" do
    sign_in(@admin)
    update(@user, lab_operator: true, system_admin: true)
    assert_response :success
    assert @user.reload.lab_operator?
    assert @user.system_admin?
    assert AuditEvent.exists?(action: "user:update", actor: @admin)
  end

  test "lab-operator approval cannot be withdrawn while the account holds the role" do
    sign_in(@admin)
    update(@operator, lab_operator: false)
    assert_response :unprocessable_entity
    assert_equal "lab_operator_memberships", body["error"]
    assert_equal [ "Admin users lab" ], body["projects"]
    assert @operator.reload.lab_operator?
  end

  test "disabling ends sessions and tokens and refuses sign-in, password reset, and access" do
    _, token = PersonalAccessToken.issue!(user: @user, project: @project, name: "CLI",
      scopes: %w[experiments:read], expires_at: 1.day.from_now)
    sign_in(@admin)
    update(@user, disabled: true)
    assert_response :success
    assert body.dig("user", "disabled")
    assert @user.reload.disabled?
    assert_empty @user.sessions
    assert @user.personal_access_tokens.all?(&:revoked_at)

    delete api_session_path, headers: csrf
    sign_in(@user)
    assert_response :forbidden
    assert_equal "account_disabled", body["error"]

    get api_project_path(@project.public_id), headers: { "Authorization" => "Bearer #{token}" }
    assert_response :unauthorized

    assert_no_enqueued_emails do
      post api_password_resets_path, params: { email_address: @user.email_address }, headers: csrf, as: :json
    end
    assert_response :accepted

    assert_not Access::Policy.new(@user, @project).permits_scope?("experiments:read")
  end

  test "an existing browser session of a disabled account stops working" do
    sign_in(@user)
    assert_response :created
    @user.update!(disabled_at: Time.current) # disabled elsewhere, session row left behind
    get api_project_path(@project.public_id)
    assert_response :unauthorized
  end

  test "a disabled account can be re-enabled" do
    @user.disable!
    sign_in(@admin)
    update(@user, disabled: false)
    assert_response :success
    assert_not @user.reload.disabled?
    delete api_session_path, headers: csrf
    sign_in(@user)
    assert_response :created
  end

  test "an admin cannot remove their own admin rights or disable themselves" do
    sign_in(@admin)
    update(@admin, system_admin: false)
    assert_response :unprocessable_entity
    assert_equal "cannot_change_self", body["error"]
    update(@admin, disabled: true)
    assert_response :unprocessable_entity
    assert @admin.reload.system_admin?
    assert_not @admin.disabled?
  end

  test "the installation keeps at least one active system admin" do
    other = User.create!(email_address: "adm-other@example.test", password: PASSWORD, system_admin: true)
    sign_in(@admin)
    update(other, disabled: true)
    assert_response :success, "another active admin remains"

    @admin.update_columns(system_admin: true)
    second = User.create!(email_address: "adm-second@example.test", password: PASSWORD, system_admin: true)
    update(second, system_admin: false)
    assert_response :success
    # @admin is now the only active admin; nobody else may be demoted into that state
    # and @admin cannot demote themselves.
    update(@admin, system_admin: false)
    assert_response :unprocessable_entity
  end

  test "non-admins and personal tokens cannot administer accounts" do
    sign_in(@operator)
    get api_admin_users_path
    assert_response :not_found
    update(@user, system_admin: true)
    assert_response :not_found
    assert_not @user.reload.system_admin?

    _, token = PersonalAccessToken.issue!(user: @admin, project: Project.create!(name: "Admin tokens").tap { |p|
      Membership.create!(user: @admin, project: p, role: "project_maintainer") }, name: "CLI",
      scopes: %w[experiments:read], expires_at: 1.day.from_now)
    get api_admin_users_path, headers: { "Authorization" => "Bearer #{token}" }
    assert_response :forbidden
  end

  test "the session reports whether the user is a system admin" do
    sign_in(@admin)
    get api_session_path
    assert_equal true, body.dig("user", "system_admin")
  end
end
