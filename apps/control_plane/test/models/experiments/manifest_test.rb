require "test_helper"

class Experiments::ManifestTest < ActiveSupport::TestCase
  setup do
    @plan = Experiments::Plan.create!(title: "Pi baseline", project: Project.create!(name: "Research"))
  end

  test "stores the RFC 8785 digest independent of input key order" do
    first = @plan.manifests.create!(revision: 1, schema_version: "0.1", content: { "z" => [ 3, 2 ], "a" => { "b" => 1.0, "a" => true } })
    second = @plan.manifests.create!(revision: 2, schema_version: "0.1", content: { "a" => { "a" => true, "b" => 1.0 }, "z" => [ 3, 2 ] })

    expected = Digest::SHA256.hexdigest('{"a":{"a":true,"b":1},"z":[3,2]}')
    assert_equal expected, first.reload.content_sha256
    assert_equal expected, second.reload.content_sha256
    assert_equal "RFC8785", first.canonicalization
  end

  test "accepted content survives model and direct database update attempts" do
    manifest = @plan.manifests.create!(revision: 1, schema_version: "0.1", content: { "source" => "commit-a" })
    manifest.accept!
    original_digest = manifest.content_sha256

    assert_equal "accepted", manifest.reload.state
    assert_not manifest.update(content: { "source" => "commit-b" })
    assert_not manifest.destroy
    assert_raises(ActiveRecord::StatementInvalid) do
      Experiments::Manifest.transaction(requires_new: true) do
        Experiments::Manifest.where(id: manifest.id).update_all(content: { "source" => "commit-b" })
      end
    end
    assert_raises(ActiveRecord::StatementInvalid) do
      Experiments::Manifest.transaction(requires_new: true) do
        Experiments::Manifest.where(id: manifest.id).delete_all
      end
    end

    assert_equal({ "source" => "commit-a" }, manifest.reload.content)
    assert_equal original_digest, manifest.content_sha256
  end

  test "revision creates a new draft without changing accepted evidence" do
    original = @plan.manifests.create!(revision: 1, schema_version: "0.1", content: { "source" => "commit-a" })
    original.accept!

    revision = original.revise!(content: { "source" => "commit-b" })
    assert_equal 2, revision.revision
    assert_equal "draft", revision.state
    assert_equal({ "source" => "commit-a" }, original.reload.content)
    assert_not_equal original.content_sha256, revision.content_sha256
  end

  test "rejects invalid manifest shape and duplicate revision" do
    assert_not @plan.manifests.new(revision: 1, schema_version: "0.1", content: [ 1, 2 ]).valid?
    @plan.manifests.create!(revision: 1, schema_version: "0.1", content: { "source" => "a" })
    assert_not @plan.manifests.new(revision: 1, schema_version: "0.1", content: { "source" => "b" }).valid?
  end
end
