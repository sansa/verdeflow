require "test_helper"

class EvidenceStoreTest < ActiveSupport::TestCase
  def key = "artifacts/#{SecureRandom.uuid}"

  test "writes bytes read-only and reads them back" do
    k = key
    path = EvidenceStore.write!(k, "{\"samples\":[]}")
    assert_equal "{\"samples\":[]}", EvidenceStore.read(k)
    assert_not File.writable?(path), "stored evidence is read-only"
    assert_empty Dir.glob("#{path}.*.tmp"), "no temp file left behind"
  end

  test "returns nil for a key with nothing stored" do
    assert_nil EvidenceStore.read(key)
  end

  test "refuses keys outside the artifact namespace" do
    [ "../etc/passwd", "artifacts/../../x", "artifacts/not-a-uuid", "/abs/path" ].each do |bad|
      assert_raises(EvidenceStore::InvalidKey) { EvidenceStore.read(bad) }
      assert_raises(EvidenceStore::InvalidKey) { EvidenceStore.write!(bad, "x") }
    end
  end
end
