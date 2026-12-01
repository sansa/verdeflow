require "test_helper"

class MeasurementEvidenceTest < ActiveSupport::TestCase
  setup do
    manifest = Experiments::Plan.create!(project: Project.create!(name: "Evidence lab"), title: "Plan")
      .manifests.create!(revision: 1, schema_version: "0.1.0", content: { "method" => { "measurement_window_s" => 2 } })
    manifest.accept!
    @run = manifest.start_repetition!(index: 1)
    @attempt = @run.start_attempt!
  end

  test "stores the evidence bytes and seals against the stored digest" do
    canonical = { "schema_version" => "0.1.0", "stream" => { "boundary" => "component_rapl" }, "samples" => [] }
    artifact, bytes = MeasurementEvidence.seal_canonical!(run: @run, attempt: @attempt, canonical: canonical)

    assert artifact.sealed?
    assert_equal bytes, EvidenceStore.read(artifact.storage_key)
    assert_equal Digest::SHA256.hexdigest(bytes), artifact.sha256
    assert_equal "component_rapl", artifact.measurement_boundary
  end

  test "refuses to continue when the stored bytes do not match" do
    original = EvidenceStore.method(:read)
    EvidenceStore.singleton_class.send(:define_method, :read) { |_key| "corrupted" }
    assert_raises(MeasurementEvidence::NotRetained) do
      MeasurementEvidence.seal!(run: @run, attempt: @attempt, kind: "canonical_samples", document: { "a" => 1 })
    end
    assert_equal "rejected", Experiments::Artifact.last.state
  ensure
    EvidenceStore.singleton_class.send(:define_method, :read, original)
  end
end
