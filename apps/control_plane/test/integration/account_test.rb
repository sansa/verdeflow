require "test_helper"

# Self-service account (#91): forgot/reset password via an emailed link (token
# in the #fragment, completed in the body), changing your password, and
# listing or ending your own sessions.
class AccountTest < ActionDispatch::IntegrationTest
  include ActionMailer::TestHelper

  PASSWORD = "a-very-long-secret".freeze
  NEW_PASSWORD = "an-even-longer-secret".freeze

  setup do
    @previous_adapter = ActiveJob::Base.queue_adapter
    ActiveJob::Base.queue_adapter = :test
    @user = User.create!(email_address: "acct-user@example.test", password: PASSWORD)
    @other = User.create!(email_address: "acct-other@example.test", password: PASSWORD)
    @project = Project.create!(name: "Account lab")
    Membership.create!(user: @user, project: @project, role: "researcher")
  end

  teardown do
    ActiveJob::Base.queue_adapter = @previous_adapter
  end

  def body = JSON.parse(response.body)

  def csrf
    get api_csrf_path
    { "X-CSRF-Token" => JSON.parse(response.body).fetch("csrf_token") }
  end

  def sign_in(user = @user, password: PASSWORD)
    post api_session_path, params: { email_address: user.email_address, password: password }, headers: csrf, as: :json
  end

  def reset_link_for(user)
    perform_enqueued_jobs do
      post api_password_resets_path, params: { email_address: user.email_address }, headers: csrf, as: :json
    end
    assert_response :accepted
    ActionMailer::Base.deliveries.last.text_part.body.to_s[%r{http://localhost:5173/reset-password#\S+}]
  end

  def complete(token, password: NEW_PASSWORD, confirmation: password)
    post api_password_reset_complete_path,
      params: { token: token, password: password, password_confirmation: confirmation }, headers: csrf, as: :json
  end

  test "a reset link completes in the body, ends sessions and tokens, and is single use" do
    _, token = PersonalAccessToken.issue!(user: @user, project: @project, name: "CLI",
      scopes: %w[experiments:read], expires_at: 1.day.from_now)
    sign_in
    assert_response :created
    delete api_session_path, headers: csrf

    link = reset_link_for(@user)
    assert link, "the email carries a link to the reset page"
    secret = link.split("#", 2).last

    complete(secret)
    assert_response :no_content
    assert_empty @user.reload.sessions
    assert @user.personal_access_tokens.all?(&:revoked_at)
    assert AuditEvent.exists?(action: "password:reset", actor: @user)

    sign_in(password: NEW_PASSWORD)
    assert_response :created

    complete(secret, password: "yet-another-long-secret")
    assert_response :unprocessable_entity, "a used link no longer works"
    assert_equal "invalid_reset_token", body["error"]

    get api_project_path(@project.public_id), headers: { "Authorization" => "Bearer #{token}" }
    assert_response :unauthorized
  end

  test "an unknown email is accepted silently and sends nothing" do
    assert_no_enqueued_emails do
      post api_password_resets_path, params: { email_address: "nobody@example.test" }, headers: csrf, as: :json
    end
    assert_response :accepted
  end

  test "a short password or a bad token changes nothing" do
    secret = reset_link_for(@user).split("#", 2).last
    complete(secret, password: "short")
    assert_response :unprocessable_entity
    complete("not-a-token")
    assert_response :unprocessable_entity
    assert_equal "invalid_reset_token", body["error"]
    sign_in
    assert_response :created, "the old password still works"
  end

  test "changing the password needs the current one and ends other sessions" do
    other_browser = open_session
    other_browser.get api_csrf_path
    other_browser.post api_session_path, params: { email_address: @user.email_address, password: PASSWORD },
      headers: { "X-CSRF-Token" => JSON.parse(other_browser.response.body)["csrf_token"] }, as: :json
    assert_equal 201, other_browser.response.status

    sign_in
    patch api_account_password_path, params: { current_password: "wrong-password-here", password: NEW_PASSWORD,
      password_confirmation: NEW_PASSWORD }, headers: csrf, as: :json
    assert_response :unprocessable_entity
    assert_equal "invalid_current_password", body["error"]

    patch api_account_password_path, params: { current_password: PASSWORD, password: NEW_PASSWORD,
      password_confirmation: NEW_PASSWORD }, headers: csrf, as: :json
    assert_response :no_content
    assert @user.reload.authenticate(NEW_PASSWORD)
    assert_equal 1, @user.sessions.count, "only the current session remains"

    get api_session_path
    assert_response :success
    other_browser.get api_session_path
    assert_equal 401, other_browser.response.status
  end

  test "lists own active sessions and ends one, including the current one" do
    sign_in
    get api_account_sessions_path
    assert_response :success
    assert_equal [ true ], body["sessions"].map { |s| s["current"] }

    old = @user.sessions.create!(user_agent: "old browser", ip_address: "10.0.0.9")
    get api_account_sessions_path
    assert_equal 2, body["sessions"].size

    delete api_account_session_path(old), headers: csrf
    assert_response :no_content
    assert_not Session.exists?(old.id)

    current = @user.sessions.sole
    delete api_account_session_path(current), headers: csrf
    assert_response :no_content
    get api_session_path
    assert_response :unauthorized
  end

  test "another user's session cannot be ended" do
    foreign = @other.sessions.create!(user_agent: "x", ip_address: "10.0.0.1")
    sign_in
    delete api_account_session_path(foreign), headers: csrf
    assert_response :not_found
    assert Session.exists?(foreign.id)
  end
end
