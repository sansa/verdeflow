require "test_helper"

# A manifest's run history: the runs index returns each run with its latest
# attempt state and latest result summary, so the UI can list past runs.
class RunHistoryTest < ActionDispatch::IntegrationTest
  setup do
    @viewer = User.create!(email_address: "history-viewer@example.test", password: "a-very-long-secret")
    @outsider = User.create!(email_address: "history-outsider@example.test", password: "a-very-long-secret")
    @project = Project.create!(name: "History lab")
    other = Project.create!(name: "Other lab")
    Membership.create!(user: @viewer, project: @project, role: "viewer")
    Membership.create!(user: @outsider, project: other, role: "researcher")
    _, @read = PersonalAccessToken.issue!(user: @viewer, project: @project, name: "Viewer",
      scopes: %w[experiments:read], expires_at: 1.day.from_now)
    _, @outsider_read = PersonalAccessToken.issue!(user: @outsider, project: other, name: "Outsider",
      scopes: %w[experiments:read], expires_at: 1.day.from_now)

    @manifest = Experiments::Plan.create!(project: @project, title: "Plan")
      .manifests.create!(revision: 1, schema_version: "0.1.0", content: { "method" => { "measurement_window_s" => 5 } })
    @manifest.accept!

    @measured = @manifest.start_repetition!(index: 1)
    attempt = @measured.start_attempt!
    attempt.transition_to!(:running)
    Experiments::Result.ingest!(attempt: attempt, document: result_document(outcome: "partial", gross: 9.0))
    Experiments::Result.ingest!(attempt: attempt, document: result_document(outcome: "valid", gross: 12.5, version: "0.2.0"))
    attempt.transition_to!(:succeeded)
    @measured.transition_to!(:finished)

    @pending = @manifest.start_repetition!(index: 2)
    @pending.start_attempt!
  end

  def body = JSON.parse(response.body)

  def result_document(outcome:, gross:, version: "0.1.0")
    { "schema_version" => "0.1.0", "measurement_outcome" => outcome, "measurement_class" => "software_estimated",
      "observable" => "energy_counter", "boundary" => "component_rapl", "gross_energy_j" => gross,
      "coverage" => { "known" => true, "fraction" => 1.0 },
      "provenance" => { "analysis_method" => "energy-v0.1", "analysis_version" => version } }
  end

  def list_runs(token)
    get api_project_manifest_runs_path(@project.public_id, @manifest.id), params: { sort: "repetition", dir: "asc" },
      headers: { "Authorization" => "Bearer #{token}" }
  end

  test "lists each run with its latest attempt state and latest result summary" do
    list_runs(@read)
    assert_response :success
    measured, pending = body["runs"]

    assert_equal [ 1, 2 ], body["runs"].map { |r| r["repetition_index"] }
    assert_equal "finished", measured["state"]
    assert_equal "succeeded", measured["latest_attempt_state"]
    assert_equal 1, measured["attempt_count"]
    assert_equal "valid", measured.dig("latest_result", "measurement_outcome"), "the most recent analysis version"
    assert_in_delta 12.5, measured.dig("latest_result", "gross_energy_j")
    assert_equal "software_estimated", measured.dig("latest_result", "measurement_class")
    assert_equal({ "known" => true, "fraction" => 1.0 }, measured.dig("latest_result", "coverage"))

    assert_equal "pending", pending["latest_attempt_state"]
    assert_nil pending["latest_result"]
    assert_equal 2, body.dig("pagination", "total")
  end

  test "another project's member cannot list the runs" do
    list_runs(@outsider_read)
    assert_includes [ 403, 404 ], response.status
  end
end
