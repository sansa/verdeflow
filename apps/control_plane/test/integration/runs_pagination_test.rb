require "test_helper"

# Server-side filtering, sorting, and pagination of runs (RunsQuery): the
# manifest's runs list and the plan's runs list across its manifests.
class RunsPaginationTest < ActionDispatch::IntegrationTest
  CONTENT = { "schema_version" => "0.1.0", "method" => { "measurement_window_s" => 10 },
              "measurement" => { "instruments" => [ { "kind" => "simulated", "schema_version" => "1.0.0", "config" => {} } ] } }.freeze

  setup do
    owner = User.create!(email_address: "pages@example.test", password: "a-very-long-secret")
    @project = Project.create!(name: "Paging lab")
    Membership.create!(user: owner, project: @project, role: "researcher")
    _, @token = PersonalAccessToken.issue!(user: owner, project: @project, name: "CLI",
      scopes: %w[experiments:read], expires_at: 1.day.from_now)
    @plan = Experiments::Plan.create!(project: @project, title: "Plan", created_by_id: owner.id)
    @manifest = @plan.manifests.create!(revision: 1, schema_version: "0.1.0", content: CONTENT)
    @manifest.accept!
    @other = @plan.manifests.create!(revision: 2, schema_version: "0.1.0", content: CONTENT.merge("method" => { "measurement_window_s" => 11 }))
    @other.accept!

    # 12 runs on the first manifest: a baseline (2 W) and loaded runs at rising power and rates.
    @baseline = make_run(@manifest, 1, condition: "baseline", power: 2.0, outcome: "valid", at: 1.hour.ago)
    (2..12).each do |i|
      make_run(@manifest, i, power: 2.0 + i, outcome: i == 5 ? "partial" : "valid", rps: 100.0 * i, requests: 1000,
        baseline: @baseline, at: (13 - i).minutes.ago)
    end
    make_run(@manifest, 13, state_only: true, at: 1.minute.ago) # no result yet
    3.times { |i| make_run(@other, i + 1, power: 3.0, outcome: "valid", at: (30 + i).minutes.ago) }
  end

  def make_run(manifest, index, condition: "load", power: nil, outcome: nil, rps: nil, requests: nil, baseline: nil, at:, state_only: false)
    run = manifest.start_repetition!(index: index)
    attempt = run.start_attempt!
    run.update_columns(condition: condition, baseline_run_id: baseline&.id, created_at: at)
    return run if state_only

    if rps
      Experiments::ParticipantEvent.create!(attempt_id: attempt.id, role: "load_generator", machine_identity: "x", operation: "complete",
        received_at: at, payload: { "kind" => "http_load", "rps" => rps, "requests" => requests, "latency_ms" => { "p95" => 1000.0 / index } })
    end
    Experiments::Result.ingest!(attempt: attempt, document: {
      "measurement_outcome" => outcome, "measurement_class" => "simulated", "gross_energy_j" => power * 10,
      "mean_power_w" => power, "window" => { "duration_s" => 10.0 },
      "provenance" => { "analysis_method" => "energy-v0.1", "analysis_version" => "0.3.0" } })
    attempt.update_columns(state: outcome == "valid" ? "succeeded" : "failed")
    run.update_columns(state: outcome == "valid" ? "finished" : "failed")
    run
  end

  def body = JSON.parse(response.body)
  def headers = { "Authorization" => "Bearer #{@token}" }
  def list(**params) = get(api_project_manifest_runs_path(@project.public_id, @manifest.id), params: params, headers: headers)

  test "pages the runs, newest first by default" do
    list(per_page: 5)
    assert_response :success
    assert_equal({ "page" => 1, "per_page" => 5, "total" => 13, "total_pages" => 3 }, body["pagination"])
    assert_equal 13, body["unfiltered_total"]
    assert_equal [ 13, 12, 11, 10, 9 ], body["runs"].map { |r| r["repetition_index"] }
    assert_equal [ "started", "desc" ], body.values_at("sort", "dir")

    list(per_page: 5, page: 3)
    assert_equal [ 3, 2, 1 ], body["runs"].map { |r| r["repetition_index"] }
    list(per_page: 5, page: 99)
    assert_equal 3, body.dig("pagination", "page"), "a page past the end clamps to the last"
  end

  test "sorts by derived figures, with missing values last" do
    list(sort: "energy", dir: "desc", per_page: 3)
    assert_equal [ 12, 11, 10 ], body["runs"].map { |r| r["repetition_index"] }

    list(sort: "rps", dir: "asc", per_page: 20)
    indices = body["runs"].map { |r| r["repetition_index"] }
    assert_equal [ 2, 3, 4 ], indices.first(3)
    assert_equal [ 1, 13 ].sort, indices.last(2).sort, "runs without a load summary sort last"

    # Net energy per request: (power − 2 W baseline) × 10 s ÷ 1000 requests, valid only (run 5 is partial).
    list(sort: "net_mj", dir: "desc", per_page: 3)
    assert_equal [ 12, 11, 10 ], body["runs"].map { |r| r["repetition_index"] }
    assert_in_delta 120.0, body["runs"].first["net_mj_per_request"], 1e-6, "the SQL sort agrees with RunMetrics"
    list(sort: "net_mj", dir: "asc", per_page: 20)
    assert_nil body["runs"].last["net_mj_per_request"]
  end

  test "filters on the server before paging" do
    list(outcome: "valid", condition: "load", per_page: 100)
    assert_equal 10, body.dig("pagination", "total")
    assert_equal 13, body["unfiltered_total"]
    list(outcome: "partial")
    assert_equal [ 5 ], body["runs"].map { |r| r["repetition_index"] }
    list(outcome: "none")
    assert_equal [ 13 ], body["runs"].map { |r| r["repetition_index"] }
    list(attempt: "failed")
    assert_equal [ 5 ], body["runs"].map { |r| r["repetition_index"] }
    list(started_from: 270.seconds.ago.utc.iso8601, per_page: 100) # between runs 8 (5 min ago) and 9 (4 min ago)
    assert_equal [ 13, 12, 11, 10, 9 ], body["runs"].map { |r| r["repetition_index"] }
    list(started_from: "yesterday")
    assert_response :unprocessable_entity
  end

  test "the plan's runs span its manifests, each with its revision" do
    get runs_api_project_plan_path(@project.public_id, @plan.public_id), params: { sort: "revision", dir: "desc", per_page: 3 }, headers: headers
    assert_response :success
    assert_equal 16, body.dig("pagination", "total")
    assert_equal [ 2, 2, 2 ], body["runs"].map { |r| r["revision"] }
  end
end
