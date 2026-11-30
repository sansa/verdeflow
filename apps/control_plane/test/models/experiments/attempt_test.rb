require "test_helper"

class Experiments::AttemptTest < ActiveSupport::TestCase
  test "records lifecycle timestamps and rejects invalid transitions" do
    plan = Experiments::Plan.create!(title: "Pi baseline", project: Project.create!(name: "Research"))
    manifest = plan.manifests.create!(revision: 1, schema_version: "0.1", content: { "source" => "commit-a" })
    manifest.accept!
    attempt = manifest.start_repetition!(index: 1).start_attempt!

    assert_raises(ActiveRecord::RecordInvalid) { attempt.transition_to!(:succeeded) }
    attempt.reload
    attempt.transition_to!(:running)
    attempt.transition_to!(:succeeded)

    assert attempt.started_at
    assert_operator attempt.finished_at, :>=, attempt.started_at
    assert_raises(ActiveRecord::RecordInvalid) { attempt.transition_to!(:running) }
  end
end
