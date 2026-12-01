require "test_helper"

# Draft manifests can be edited or discarded by the plan's owner; an accepted
# manifest is immutable and can be neither.
class ManifestDraftsTest < ActionDispatch::IntegrationTest
  def content(window_s = 5)
    { "schema_version" => "0.1.0", "method" => { "measurement_window_s" => window_s },
      "measurement" => { "instruments" => [ { "kind" => "simulated", "schema_version" => "1.0.0", "config" => { "power_w" => 10 } } ] } }
  end

  setup do
    owner = User.create!(email_address: "drafts-owner@example.test", password: "a-very-long-secret")
    other = User.create!(email_address: "drafts-other@example.test", password: "a-very-long-secret")
    @project = Project.create!(name: "Drafts lab")
    Membership.create!(user: owner, project: @project, role: "researcher")
    Membership.create!(user: other, project: @project, role: "researcher")
    _, @owner_token = PersonalAccessToken.issue!(user: owner, project: @project, name: "CLI",
      scopes: %w[experiments:read experiments:write], expires_at: 1.day.from_now)
    _, @other_token = PersonalAccessToken.issue!(user: other, project: @project, name: "CLI",
      scopes: %w[experiments:read experiments:write], expires_at: 1.day.from_now)
    @plan = Experiments::Plan.create!(project: @project, title: "Plan", created_by_id: owner.id)
    @draft = @plan.manifests.create!(revision: 1, schema_version: "0.1.0", content: content)
  end

  def body = JSON.parse(response.body)
  def auth(token) = { "Authorization" => "Bearer #{token}" }
  def path(manifest) = api_project_manifest_path(@project.public_id, manifest.id)

  test "the owner edits a draft in place, and its digest follows the content" do
    before = @draft.content_sha256
    patch path(@draft), params: { content: content(9) }, headers: auth(@owner_token), as: :json
    assert_response :success
    @draft.reload
    assert_equal 9, @draft.content.dig("method", "measurement_window_s")
    assert_equal 1, @draft.revision
    assert_not_equal before, @draft.content_sha256
  end

  test "the owner discards a draft, audited" do
    delete path(@draft), headers: auth(@owner_token), as: :json
    assert_response :success
    assert body["discarded"]
    assert_not Experiments::Manifest.exists?(@draft.id)
    assert AuditEvent.exists?(action: "manifest:discard", resource_id: @draft.id.to_s)
  end

  test "an accepted manifest can be neither edited nor discarded" do
    @draft.accept!
    delete path(@draft), headers: auth(@owner_token), as: :json
    assert_response :unprocessable_entity
    assert_equal "manifest_not_draft", body["error"]
    patch path(@draft), params: { content: content(9) }, headers: auth(@owner_token), as: :json
    assert_response :unprocessable_entity
    assert Experiments::Manifest.exists?(@draft.id)
    assert_equal 5, @draft.reload.content.dig("method", "measurement_window_s")
  end

  test "another researcher cannot discard the owner's draft" do
    delete path(@draft), headers: auth(@other_token), as: :json
    assert_response :forbidden
    assert Experiments::Manifest.exists?(@draft.id)
  end
end
