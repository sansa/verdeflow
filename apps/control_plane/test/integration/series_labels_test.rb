require "test_helper"
require "pdf/reader"
require "zip"

# Series names and labels (#26): a human-friendly name ("Series N" unless given)
# and an optional label, settable when a series is started and editable later;
# runs, summaries and reports can be filtered to a series or a label.
class SeriesLabelsTest < ActionDispatch::IntegrationTest
  include ActiveJob::TestHelper

  CONTENT = { "schema_version" => "0.1.0", "repetitions" => 2, "method" => { "measurement_window_s" => 10 },
              "measurement" => { "instruments" => [ { "kind" => "simulated", "schema_version" => "1.0.0", "config" => {} } ] } }.freeze

  setup do
    @previous_adapter = ActiveJob::Base.queue_adapter
    ActiveJob::Base.queue_adapter = :test
    owner = User.create!(email_address: "labels@example.test", password: "a-very-long-secret")
    @project = Project.create!(name: "Label lab")
    Membership.create!(user: owner, project: @project, role: "researcher")
    _, @token = PersonalAccessToken.issue!(user: owner, project: @project, name: "CLI",
      scopes: %w[experiments:read experiments:write artifacts:read], expires_at: 1.day.from_now)
    @plan = Experiments::Plan.create!(project: @project, title: "Idle comparison", created_by_id: owner.id)
    @manifest = @plan.manifests.create!(revision: 1, schema_version: "0.1.0", content: CONTENT).tap(&:accept!)
    # Two finished series of the same manifest: desktop (3 W) and headless (2 W).
    @desktop = series_with_runs(name: "Desktop idle", label: "Desktop", power: 3.0, first_index: 1)
    @headless = series_with_runs(name: nil, label: "headless", power: 2.0, first_index: 10)
  end

  teardown { ActiveJob::Base.queue_adapter = @previous_adapter }

  def series_with_runs(name:, label:, power:, first_index:)
    series = Experiments::Series.for_manifest!(@manifest, created_by_id: nil, name: name, label: label)
    series.update!(state: "finished")
    2.times do |i|
      run = @manifest.start_repetition!(index: first_index + i)
      attempt = run.start_attempt!
      run.update_columns(series_id: series.id, series_position: i + 1, state: "finished")
      Experiments::Result.ingest!(attempt: attempt, document: {
        "measurement_outcome" => "valid", "measurement_class" => "simulated", "gross_energy_j" => power * 10,
        "mean_power_w" => power, "window" => { "duration_s" => 10.0 },
        "provenance" => { "analysis_method" => "energy-v0.1", "analysis_version" => "0.3.0" } })
      attempt.update_columns(state: "succeeded")
    end
    series
  end

  def headers = { "Authorization" => "Bearer #{@token}" }
  def body = JSON.parse(response.body)

  test "series get a default name and a normalized label" do
    assert_equal [ "Desktop idle", "desktop" ], [ @desktop.name, @desktop.label ]
    assert_equal [ "Series 2", "headless" ], [ @headless.name, @headless.label ], "unnamed: Series N among the manifest's series"
    third = Experiments::Series.for_manifest!(@manifest, created_by_id: nil, label: "  Pilot Run  ")
    assert_equal [ "Series 3", "pilot-run" ], [ third.name, third.label ]
  end

  test "a series can be named and labelled when started, and renamed later" do
    post api_project_manifest_series_index_path(@project.public_id, @manifest.id),
      params: { name: "Retest", label: "retest", queue: true }, headers: headers, as: :json
    assert_response :created
    assert_equal [ "Retest", "retest" ], body["series"].values_at("name", "label")

    patch api_project_series_update_path(@project.public_id, @headless.public_id),
      params: { name: "Headless idle", label: "console" }, headers: headers, as: :json
    assert_response :success
    assert_equal [ "Headless idle", "console" ], body["series"].values_at("name", "label")

    patch api_project_series_update_path(@project.public_id, @headless.public_id), params: { label: "" }, headers: headers, as: :json
    assert_nil body.dig("series", "label"), "a blank label removes it"

    patch api_project_series_update_path(@project.public_id, @headless.public_id), params: { label: "-bad!" }, headers: headers, as: :json
    assert_response :unprocessable_entity
    assert_equal "invalid_series", body["error"]
  end

  test "runs filter by series label or series, with options and outcome counts for summaries" do
    get api_project_manifest_runs_path(@project.public_id, @manifest.id), params: { series_label: "Desktop" }, headers: headers
    assert_response :success
    assert_equal 2, body.dig("pagination", "total")
    assert(body["runs"].all? { |r| r["series_label"] == "desktop" && r["series_name"] == "Desktop idle" })
    assert_equal({ "valid" => 2, "partial" => 0, "failed" => 0, "none" => 0 }, body["outcome_counts"])
    assert_equal [ "Desktop idle", "Series 2" ], body["series_options"].map { |s| s["name"] }, "options list every series, unfiltered"

    get api_project_manifest_runs_path(@project.public_id, @manifest.id), params: { series: @headless.public_id }, headers: headers
    assert_equal 2, body.dig("pagination", "total")
    assert(body["runs"].all? { |r| r["series_id"] == @headless.public_id })

    get runs_api_project_plan_path(@project.public_id, @plan.public_id), params: { series_label: "headless" }, headers: headers
    assert_equal 2, body.dig("pagination", "total")
  end

  test "the PDF report covers only the filtered runs and says so; the export names each run's series" do
    get api_project_manifest_report_path(@project.public_id, @manifest.id), params: { series_label: "desktop" }, headers: headers
    assert_response :success
    text = PDF::Reader.new(StringIO.new(response.body)).pages.map(&:text).join("\n").squeeze(" ")
    assert_includes text, "Filtered: only runs matching series label “desktop”"
    assert_includes text, "Desktop idle"
    assert_includes text, "Runs 2 (2 load)"
    assert_not_includes text, "Series 2 (headless)"

    get export_api_project_manifest_path(@project.public_id, @manifest.id), headers: headers
    csv = nil
    Zip::InputStream.open(StringIO.new(response.body)) do |zip|
      while (entry = zip.get_next_entry)
        csv = zip.read if entry.name == "runs.csv"
      end
    end
    rows = CSV.parse(csv, headers: true)
    assert_equal %w[desktop desktop headless headless], rows.map { |r| r["series_label"] }.sort
    assert_includes rows.map { |r| r["series_name"] }, "Desktop idle"
  end
end
