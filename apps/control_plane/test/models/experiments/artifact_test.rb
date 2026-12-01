require "test_helper"

class Experiments::ArtifactTest < ActiveSupport::TestCase
  DIGEST = "b" * 64

  setup do
    project = Project.create!(name: "Artifact lab")
    manifest = Experiments::Plan.create!(project: project, title: "Plan")
      .manifests.create!(revision: 1, schema_version: "0.1.0", content: { "x" => 1 })
    manifest.accept!
    @run = manifest.start_repetition!(index: 1)
  end

  def declare(expected_bytes: 1024, expected_sha256: DIGEST)
    @run.artifacts.create!(kind: "native_raw", expected_bytes: expected_bytes,
      expected_sha256: expected_sha256, storage_key: "artifacts/#{SecureRandom.uuid}")
  end

  test "an exact match seals the artifact" do
    artifact = declare
    artifact.seal!(byte_size: 1024, sha256: DIGEST)
    assert artifact.sealed?
    assert_not_nil artifact.sealed_at
    assert_nil artifact.rejected_reason
  end

  test "a size mismatch is rejected and stays unusable" do
    artifact = declare(expected_bytes: 1024)
    artifact.seal!(byte_size: 512, sha256: DIGEST)
    assert_not artifact.sealed?
    assert_equal "rejected", artifact.state
    assert_equal "size_mismatch", artifact.rejected_reason
  end

  test "a checksum mismatch is rejected and stays unusable" do
    artifact = declare(expected_sha256: DIGEST)
    artifact.seal!(byte_size: 1024, sha256: "c" * 64)
    assert_equal "rejected", artifact.state
    assert_equal "checksum_mismatch", artifact.rejected_reason
  end

  test "only sealed artifacts count as usable evidence" do
    sealed = declare
    sealed.seal!(byte_size: 1024, sha256: DIGEST)
    rejected = declare
    rejected.seal!(byte_size: 1, sha256: DIGEST)
    declare # pending

    assert_equal [ sealed.id ], Experiments::Artifact.usable_as_evidence.pluck(:id)
  end
end
