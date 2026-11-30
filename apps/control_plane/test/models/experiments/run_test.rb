require "test_helper"

class Experiments::RunTest < ActiveSupport::TestCase
  setup do
    plan = Experiments::Plan.create!(title: "Pi baseline", project: Project.create!(name: "Research"))
    @manifest = plan.manifests.create!(revision: 1, schema_version: "0.1", content: { "source" => "commit-a" })
    @manifest.accept!
  end

  test "retry attempts stay within a run while research repetitions get new runs" do
    first_run = @manifest.start_repetition!(index: 1)
    first_attempt = first_run.start_attempt!
    first_attempt.transition_to!(:failed)
    retry_attempt = first_run.start_attempt!
    second_run = @manifest.start_repetition!(index: 2)

    assert_equal [ 1, 2 ], [ first_attempt.sequence, retry_attempt.sequence ]
    assert_equal first_run.id, retry_attempt.run_id
    assert_not_equal first_run.public_id, second_run.public_id
    assert_equal 1, second_run.start_attempt!.sequence
    assert_not @manifest.runs.new(repetition_index: 1).valid?
  end

  test "cannot finish without a successful attempt or leave a terminal state" do
    run = @manifest.start_repetition!(index: 1)
    assert_raises(ActiveRecord::RecordInvalid) { run.transition_to!(:finished) }
    run.reload

    attempt = run.start_attempt!
    attempt.transition_to!(:running)
    attempt.transition_to!(:succeeded)
    run.transition_to!(:finished)

    assert_equal "finished", run.reload.state
    assert_raises(ActiveRecord::RecordInvalid) { run.transition_to!(:active) }
    run.reload
    assert_raises(ActiveRecord::RecordInvalid) { run.start_attempt! }
  end

  test "draft manifests cannot start research runs" do
    draft = @manifest.revise!(content: { "source" => "commit-b" })
    assert_raises(ActiveRecord::RecordInvalid) { draft.start_repetition!(index: 1) }
  end
end
