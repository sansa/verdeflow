require "test_helper"

# Plan cards and the plan detail page: per-plan and per-manifest run
# activity, outcome counts from each run's latest result, and energy statistics
# over valid results only.
class PlanActivityTest < ActionDispatch::IntegrationTest
  CONTENT = { "schema_version" => "0.1.0", "method" => { "measurement_window_s" => 5 },
              "measurement" => { "instruments" => [ { "kind" => "rapl", "schema_version" => "1.1.0", "config" => {} } ] } }.freeze

  setup do
    researcher = User.create!(email_address: "pa@example.test", password: "a-very-long-secret")
    @project = Project.create!(name: "Activity lab")
    Membership.create!(user: researcher, project: @project, role: "researcher")
    _, @token = PersonalAccessToken.issue!(user: researcher, project: @project, name: "CLI",
      scopes: %w[experiments:read], expires_at: 1.day.from_now)
    @plan = Experiments::Plan.create!(project: @project, title: "Baseline", created_by_id: researcher.id)
    @manifest = @plan.manifests.create!(revision: 1, schema_version: "0.1.0", content: CONTENT)
    @manifest.accept!
    @plan.manifests.create!(revision: 2, schema_version: "0.1.0", content: CONTENT) # draft, no runs
    Experiments::Plan.create!(project: @project, title: "Empty", created_by_id: researcher.id)

    [ [ "valid", 10.0 ], [ "valid", 14.0 ], [ "partial", 3.0 ], [ "failed", nil ] ].each_with_index do |(outcome, energy), i|
      run = @manifest.start_repetition!(index: i + 1)
      attempt = run.start_attempt!
      Experiments::Result.ingest!(attempt: attempt, document: {
        "measurement_outcome" => outcome, "measurement_class" => "software_estimated", "gross_energy_j" => energy,
        "provenance" => { "analysis_method" => "energy-v0.1", "analysis_version" => "0.3.0" } })
      run.update_columns(state: outcome == "failed" ? "failed" : "finished")
    end
    @manifest.start_repetition!(index: 5) # in progress
  end

  def body = JSON.parse(response.body)
  def headers = { "Authorization" => "Bearer #{@token}" }

  test "the plans list reports each plan's activity" do
    get api_project_plans_path(@project.public_id), headers: headers
    by_title = body["plans"].to_h { |p| [ p["title"], p["activity"] ] }
    assert_equal({ "manifests" => 2, "accepted_manifests" => 1, "runs" => 5, "active_runs" => 1 },
      by_title["Baseline"].slice("manifests", "accepted_manifests", "runs", "active_runs"))
    assert_equal "pending", by_title["Baseline"]["last_run_state"]
    assert_equal({ "manifests" => 0, "accepted_manifests" => 0, "runs" => 0, "active_runs" => 0,
                   "last_run_state" => nil, "last_run_at" => nil }, by_title["Empty"])
  end

  test "the plan detail reports per-manifest outcomes and energy over valid results only" do
    get api_project_plan_path(@project.public_id, @plan.public_id), headers: headers
    plan = body["plan"]
    assert_equal 5, plan.dig("activity", "runs")
    first, second = plan["manifests"]
    assert_equal [ "rapl" ], first["instruments"]
    assert_equal 5, first["measurement_window_s"]
    activity = first["activity"]
    assert_equal({ "valid" => 2, "partial" => 1, "failed" => 1 }, activity["outcomes"])
    assert_equal [ 5, 1, 3, 1 ], activity.values_at("runs", "active_runs", "finished_runs", "failed_runs")
    assert_equal 2, activity["valid_n"]
    assert_in_delta 12.0, activity["mean_energy_j"], 1e-9, "the partial result's 3 J is excluded"
    assert_in_delta Math.sqrt(8.0), activity["sd_energy_j"], 1e-6
    assert_equal({ "runs" => 0, "mean_energy_j" => nil, "last_run_state" => nil },
      second["activity"].slice("runs", "mean_energy_j", "last_run_state"))
  end
end

class PlanActivityMeanTest < ActionDispatch::IntegrationTest
  test "the manifest mean energy leaves out baselines, prime runs, and per-request profile runs" do
    owner = User.create!(email_address: "pam@example.test", password: "a-very-long-secret")
    project = Project.create!(name: "Mean lab")
    plan = Experiments::Plan.create!(project: project, title: "P", created_by_id: owner.id)
    manifest = plan.manifests.create!(revision: 1, schema_version: "0.1.0", content: PlanActivityTest::CONTENT)
    manifest.accept!
    add = lambda do |index, energy, condition: "load", request_index: nil|
      run = manifest.start_repetition!(index: index)
      attempt = run.start_attempt!
      run.update_columns(condition: condition, request_index: request_index)
      Experiments::Result.ingest!(attempt: attempt, document: {
        "measurement_outcome" => "valid", "measurement_class" => "software_estimated", "gross_energy_j" => energy,
        "provenance" => { "analysis_method" => "energy-v0.1", "analysis_version" => "0.3.0" } })
    end
    add.call(1, 10.0)
    add.call(2, 14.0)
    add.call(3, 2.0, condition: "baseline")
    add.call(4, 99.0, condition: "prime")
    activity = PlanActivity.for_manifests([ manifest ])[manifest.id]
    assert_equal 12.0, activity[:mean_energy_j]
    assert_equal false, activity[:per_request]

    add.call(5, 50.0, request_index: 0)
    activity = PlanActivity.for_manifests([ manifest ])[manifest.id]
    assert_equal 12.0, activity[:mean_energy_j], "profile runs are not averaged in"
    assert_equal true, activity[:per_request]
  end
end
