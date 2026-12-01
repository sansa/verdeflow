require "test_helper"

# Invitations (#91): a maintainer invites someone without an account; the
# invitee looks it up and accepts with a password, which creates the account,
# joins the project, and signs them in. Only a digest of the secret is stored.
class InvitationsTest < ActionDispatch::IntegrationTest
  include ActionMailer::TestHelper

  PASSWORD = "a-very-long-secret".freeze

  setup do
    @maintainer = User.create!(email_address: "inv-maintainer@example.test", password: PASSWORD)
    @researcher = User.create!(email_address: "inv-researcher@example.test", password: PASSWORD)
    @project = Project.create!(name: "Invite lab")
    Membership.create!(user: @maintainer, project: @project, role: "project_maintainer")
    Membership.create!(user: @researcher, project: @project, role: "researcher")
    ActionMailer::Base.deliveries.clear
  end

  def body = JSON.parse(response.body)

  # A fresh CSRF token for each browser mutation (it can rotate on sign-in).
  def csrf
    get api_csrf_path
    { "X-CSRF-Token" => JSON.parse(response.body).fetch("csrf_token") }
  end
  def invitations_path = api_project_invitations_path(@project.public_id)

  def sign_in(user)
    post api_session_path, params: { email_address: user.email_address, password: PASSWORD }, headers: csrf, as: :json
    assert_response :created
  end

  def invite(email = "newcomer@example.test", role: "researcher")
    post invitations_path, params: { email_address: email, role: role }, headers: csrf, as: :json
  end

  def secret_from(url) = url.split("#", 2).last

  def issue(email = "newcomer@example.test", role: "researcher")
    sign_in(@maintainer)
    invite(email, role: role)
    assert_response :created
    secret = secret_from(body["invite_url"])
    delete api_session_path, headers: csrf
    secret
  end

  def lookup(secret) = post(api_invitation_lookup_path, params: { token: secret }, headers: csrf, as: :json)

  def accept(secret, password: "correct-horse-battery", confirmation: password)
    post api_invitation_accept_path, params: { token: secret, password: password, password_confirmation: confirmation },
      headers: csrf, as: :json
  end

  test "a maintainer invites an email without an account and gets the link once" do
    sign_in(@maintainer)
    invite(" NewComer@Example.test ")
    assert_response :created

    url = body["invite_url"]
    assert_match %r{\Ahttp://localhost:5173/invite#vfinv_}, url
    assert_equal "sent", body["email"]
    assert_equal "newcomer@example.test", body.dig("invitation", "email_address")
    assert_equal "pending", body.dig("invitation", "state")

    invitation = Invitation.find_by!(public_id: body.dig("invitation", "id"))
    assert_equal Digest::SHA256.hexdigest(secret_from(url)), invitation.token_digest
    assert_not_includes invitation.attributes.values.map(&:to_s), secret_from(url), "the secret is not stored"

    mail = ActionMailer::Base.deliveries.sole
    assert_equal [ "newcomer@example.test" ], mail.to
    assert_includes mail.text_part.body.to_s, url
    assert AuditEvent.exists?(action: "invitation:create", project: @project, actor: @maintainer)

    get invitations_path
    assert_equal [ "newcomer@example.test" ], body["invitations"].map { |i| i["email_address"] }
    assert_nil body["invitations"].first["invite_url"], "the link is never shown again"
  end

  test "an existing account is added as a member instead of invited" do
    sign_in(@maintainer)
    invite(@researcher.email_address)
    assert_response :unprocessable_entity
    assert_equal "account_exists", body["error"]
  end

  test "lab_operator cannot be granted by invitation" do
    sign_in(@maintainer)
    assert_no_difference -> { Invitation.count } do
      invite(role: "lab_operator")
    end
    assert_response :unprocessable_entity
  end

  test "re-inviting the same email replaces the open invitation" do
    first = issue
    second = issue
    lookup(first)
    assert_response :not_found
    lookup(second)
    assert_response :success
    assert_equal 1, Invitation.open.where(project: @project).count
  end

  test "the invitee sees who invited them, accepts, and is signed in as a member" do
    secret = issue
    lookup(secret)
    assert_response :success
    assert_equal({ "email_address" => "newcomer@example.test", "role" => "researcher", "project_name" => "Invite lab",
      "invited_by" => "inv-maintainer@example.test" }, body["invitation"].except("expires_at"))

    accept(secret)
    assert_response :created
    user = User.find_by!(email_address: "newcomer@example.test")
    assert user.authenticate("correct-horse-battery")
    assert_equal "researcher", Membership.find_by!(user: user, project: @project).role
    assert_equal @project.public_id, body.dig("project", "id")
    assert AuditEvent.exists?(action: "invitation:accept", actor: user)

    get api_session_path
    assert_response :success
    assert_equal "newcomer@example.test", body.dig("user", "email_address")

    accept(secret)
    assert_response :not_found, "an invitation is used once"
    assert_equal "invitation_invalid", body["error"]
  end

  test "a short or mismatched password creates nothing and keeps the invitation open" do
    secret = issue
    assert_no_difference -> { User.count + Membership.count } do
      accept(secret, password: "short")
      assert_response :unprocessable_entity
      accept(secret, password: "correct-horse-battery", confirmation: "different-horse-battery")
      assert_response :unprocessable_entity
    end
    lookup(secret)
    assert_response :success
  end

  test "an expired, revoked, or unknown invitation is not usable" do
    expired = issue("expired@example.test")
    Invitation.find_by!(email_address: "expired@example.test").update!(expires_at: 1.minute.ago)
    revoked = issue("revoked@example.test")

    sign_in(@maintainer)
    delete api_project_invitation_path(@project.public_id, Invitation.find_by!(email_address: "revoked@example.test").public_id),
      headers: csrf
    assert_response :no_content
    assert AuditEvent.exists?(action: "invitation:revoke", project: @project)
    delete api_session_path, headers: csrf

    [ expired, revoked, "vfinv_unknown" ].each do |secret|
      lookup(secret)
      assert_response :not_found
      assert_no_difference -> { User.count } do
        accept(secret)
        assert_response :not_found
      end
    end
  end

  test "if an account appeared meanwhile, accepting is refused" do
    secret = issue
    User.create!(email_address: "newcomer@example.test", password: PASSWORD)
    accept(secret)
    assert_response :conflict
    assert_equal "account_exists", body["error"]
  end

  test "a researcher or a personal token cannot manage invitations" do
    sign_in(@researcher)
    get invitations_path
    assert_response :not_found
    invite
    assert_response :not_found
    delete api_session_path, headers: csrf

    _, token = PersonalAccessToken.issue!(user: @maintainer, project: @project, name: "CLI",
      scopes: %w[experiments:write], expires_at: 1.day.from_now)
    post invitations_path, params: { email_address: "x@example.test", role: "viewer" },
      headers: { "Authorization" => "Bearer #{token}" }, as: :json
    assert_response :forbidden
    assert_equal 0, Invitation.count
  end

  test "passwords shorter than the minimum are rejected for every account" do
    user = User.new(email_address: "short@example.test", password: "elevenchars")
    assert_not user.valid?
    assert user.errors.of_kind?(:password, :too_short)
  end
end
