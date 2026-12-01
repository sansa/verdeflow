require "test_helper"

class ArtifactUploadTest < ActionDispatch::IntegrationTest
  DIGEST = "d" * 64

  setup do
    @researcher = User.create!(email_address: "artifact-researcher@example.test", password: "a-very-long-secret")
    @viewer = User.create!(email_address: "artifact-viewer@example.test", password: "a-very-long-secret")
    @project = Project.create!(name: "Artifact lab")
    @other = Project.create!(name: "Other lab")
    Membership.create!(user: @researcher, project: @project, role: "researcher")
    Membership.create!(user: @researcher, project: @other, role: "researcher")
    Membership.create!(user: @viewer, project: @project, role: "viewer")

    manifest = Experiments::Plan.create!(project: @project, title: "Plan", created_by_id: @researcher.id)
      .manifests.create!(revision: 1, schema_version: "0.1.0", content: { "x" => 1 })
    manifest.accept!
    @run = manifest.start_repetition!(index: 1)

    _, @write = PersonalAccessToken.issue!(user: @researcher, project: @project, name: "CLI",
      scopes: %w[experiments:read experiments:write artifacts:read], expires_at: 1.day.from_now)
    _, @read = PersonalAccessToken.issue!(user: @viewer, project: @project, name: "Viewer",
      scopes: %w[artifacts:read], expires_at: 1.day.from_now)
  end

  def write_headers = { "Authorization" => "Bearer #{@write}" }
  def body = JSON.parse(response.body)

  def declare(expected_bytes: 2048, expected_sha256: DIGEST, headers: write_headers)
    post api_project_run_artifacts_path(@project.public_id, @run.public_id),
      params: { kind: "native_raw", expected_bytes: expected_bytes, expected_sha256: expected_sha256,
        measurement_boundary: "dc_rail" }, headers: headers, as: :json
  end

  test "declare returns a pending artifact bound to the run with a storage key" do
    declare
    assert_response :created
    assert_equal "pending", body.dig("artifact", "state")
    assert body.dig("artifact", "storage_key").present?
    assert body.dig("artifact", "public_id").present?
  end

  test "a matching upload seals and a mismatched upload is rejected and unusable" do
    declare
    sealed_id = body.dig("artifact", "public_id")
    post seal_api_project_artifact_path(@project.public_id, sealed_id),
      params: { byte_size: 2048, sha256: DIGEST }, headers: write_headers, as: :json
    assert_response :success
    assert_equal "sealed", body.dig("artifact", "state")

    declare
    rejected_id = body.dig("artifact", "public_id")
    post seal_api_project_artifact_path(@project.public_id, rejected_id),
      params: { byte_size: 99, sha256: DIGEST }, headers: write_headers, as: :json
    assert_response :unprocessable_entity
    assert_equal "artifact_rejected", body["error"]
    assert_equal "size_mismatch", body["reason"]
    assert_equal "rejected", Experiments::Artifact.find_by!(public_id: rejected_id).state
  end

  test "a read-only member cannot declare an upload" do
    declare(headers: { "Authorization" => "Bearer #{@read}" })
    assert_response :not_found
    assert_equal 0, @run.artifacts.count
  end

  test "another project's token cannot read this project's artifact" do
    declare
    artifact_id = body.dig("artifact", "public_id")
    _, other = PersonalAccessToken.issue!(user: @researcher, project: @other, name: "Other",
      scopes: %w[artifacts:read], expires_at: 1.day.from_now)

    get api_project_artifact_path(@other.public_id, artifact_id), headers: { "Authorization" => "Bearer #{other}" }
    assert_response :not_found
  end
end
