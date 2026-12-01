require "test_helper"

# One-click server-side execution: the execute endpoint enqueues RunExecutionJob,
# which runs the measurement subprocess (stubbed here), seals the canonical
# samples, ingests the result, and advances the attempt and run.
class RunExecutionTest < ActionDispatch::IntegrationTest
  include ActiveJob::TestHelper

  setup do
    @previous_adapter = ActiveJob::Base.queue_adapter
    ActiveJob::Base.queue_adapter = :test

    @researcher = User.create!(email_address: "exec-researcher@example.test", password: "a-very-long-secret")
    @viewer = User.create!(email_address: "exec-viewer@example.test", password: "a-very-long-secret")
    @project = Project.create!(name: "Exec lab")
    Membership.create!(user: @researcher, project: @project, role: "researcher")
    Membership.create!(user: @viewer, project: @project, role: "viewer")

    @manifest = Experiments::Plan.create!(project: @project, title: "Plan", created_by_id: @researcher.id)
      .manifests.create!(revision: 1, schema_version: "0.1.0",
        content: { "method" => { "measurement_window_s" => 2 },
                   "measurement" => { "instruments" => [ { "kind" => "utilization_tdp", "config" => { "tdp_w" => 28 } } ] } })
    @manifest.accept!
    @run = @manifest.start_repetition!(index: 1)
    @attempt = @run.start_attempt!

    _, @write = PersonalAccessToken.issue!(user: @researcher, project: @project, name: "CLI",
      scopes: %w[experiments:read experiments:write], expires_at: 1.day.from_now)
    _, @read = PersonalAccessToken.issue!(user: @viewer, project: @project, name: "Viewer",
      scopes: %w[experiments:read], expires_at: 1.day.from_now)
  end

  teardown do
    ActiveJob::Base.queue_adapter = @previous_adapter
  end

  def write_headers = { "Authorization" => "Bearer #{@write}" }
  def body = JSON.parse(response.body)

  # Minitest 6 removed #stub, so swap the class method and restore it.
  def with_measurer(callable)
    original = MeasureRunner.method(:run)
    MeasureRunner.singleton_class.send(:define_method, :run) { |spec| callable.call(spec) }
    yield
  ensure
    MeasureRunner.singleton_class.send(:define_method, :run, original)
  end

  def measurement_output(outcome: "partial", gross: 9.5)
    {
      "canonical_samples" => {
        "schema_version" => "0.1.0",
        "stream" => { "boundary" => "process_estimate", "observable" => "power", "samples" => [ { "t" => 0.0, "power_w" => 4.75 } ] }
      },
      "result" => {
        "schema_version" => "0.1.0", "protocol_version" => "v0.1",
        "measurement_outcome" => outcome, "measurement_class" => "software_estimated",
        "observable" => "power", "boundary" => "process_estimate", "gross_energy_j" => gross,
        "coverage" => { "known" => true, "fraction" => 0.8 },
        "provenance" => { "analysis_method" => "energy-v0.1", "analysis_version" => "0.1.0" }
      },
      "acquisition" => { "source" => "utilization_tdp" }
    }
  end

  test "executing a run enqueues the execution job" do
    assert_enqueued_with(job: RunExecutionJob, args: [ @run.public_id ]) do
      post execute_api_project_run_path(@project.public_id, @run.public_id), headers: write_headers
    end
    assert_response :accepted
    assert_equal "queued", body["status"]
  end

  test "the execution job seals samples, ingests the result, and finishes the run" do
    with_measurer(->(_spec) { measurement_output }) do
      perform_enqueued_jobs do
        post execute_api_project_run_path(@project.public_id, @run.public_id), headers: write_headers
      end
    end

    @run.reload
    @attempt.reload
    assert_equal "succeeded", @attempt.state
    assert_equal "finished", @run.state

    result = @run.results.sole
    assert_equal "software_estimated", result.measurement_class
    assert_equal "partial", result.measurement_outcome
    assert_in_delta 9.5, result.gross_energy_j, 0.001

    artifact = @run.artifacts.sole
    assert_equal "sealed", artifact.state
    assert_equal "canonical_samples", artifact.kind
    assert_equal artifact.id, result.artifact_id
  end

  test "the job stores the canonical samples and the native readings as retained evidence" do
    output = measurement_output.merge("raw" => [ { "t" => 0.0, "value" => 128_514_884_868 } ])
    with_measurer(->(_spec) { output }) do
      perform_enqueued_jobs do
        post execute_api_project_run_path(@project.public_id, @run.public_id), headers: write_headers
      end
    end

    canonical = @run.artifacts.find_by!(kind: "canonical_samples")
    native = @run.artifacts.find_by!(kind: "native_samples")
    assert canonical.sealed? && native.sealed?
    assert_equal output["canonical_samples"], JSON.parse(EvidenceStore.read(canonical.storage_key))
    assert_equal output["raw"], JSON.parse(EvidenceStore.read(native.storage_key))
  end

  test "the job passes a spec derived from the manifest instrument" do
    captured = nil
    with_measurer(->(spec) { captured = spec; measurement_output }) do
      perform_enqueued_jobs do
        post execute_api_project_run_path(@project.public_id, @run.public_id), headers: write_headers
      end
    end
    assert_equal "utilization_tdp", captured[:source]
    assert_equal 2, captured[:window_s]
    assert_equal({ "tdp_w" => 28 }, captured[:config])
    assert_equal @run.public_id, captured[:run_id]
  end

  test "a measurement failure fails the attempt without finishing the run" do
    with_measurer(->(_spec) { raise MeasureRunner::MeasurementError, "boom" }) do
      perform_enqueued_jobs do
        post execute_api_project_run_path(@project.public_id, @run.public_id), headers: write_headers
      end
    end
    @run.reload
    assert_equal "failed", @run.attempts.sole.state
    assert_equal "active", @run.state
    assert_equal 0, @run.results.count
  end

  test "a read-only member cannot execute a run" do
    post execute_api_project_run_path(@project.public_id, @run.public_id), headers: { "Authorization" => "Bearer #{@read}" }
    assert_response :not_found
  end

  test "a run without a pending attempt is not executable" do
    @attempt.transition_to!(:running)
    post execute_api_project_run_path(@project.public_id, @run.public_id), headers: write_headers
    assert_response :unprocessable_entity
    assert_equal "run_not_executable", body["error"]
  end
end
