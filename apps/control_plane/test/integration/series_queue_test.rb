require "test_helper"

# A queue of series (#26): queued series wait while any series is pending or
# running, then start one at a time, oldest first.
class SeriesQueueTest < ActionDispatch::IntegrationTest
  include ActiveJob::TestHelper

  CONTENT = { "schema_version" => "0.1.0", "repetitions" => 2, "method" => { "measurement_window_s" => 5 },
              "measurement" => { "instruments" => [ { "kind" => "simulated", "schema_version" => "1.0.0", "config" => {} } ] } }.freeze

  setup do
    @previous_adapter = ActiveJob::Base.queue_adapter
    ActiveJob::Base.queue_adapter = :test
    owner = User.create!(email_address: "queue@example.test", password: "a-very-long-secret")
    @project = Project.create!(name: "Queue lab")
    Membership.create!(user: owner, project: @project, role: "researcher")
    _, @token = PersonalAccessToken.issue!(user: owner, project: @project, name: "CLI",
      scopes: %w[experiments:read experiments:write], expires_at: 1.day.from_now)
    plan = Experiments::Plan.create!(project: @project, title: "Queued plan", created_by_id: owner.id)
    @a, @b, @c = (1..3).map do |revision|
      plan.manifests.create!(revision: revision, schema_version: "0.1.0", content: CONTENT).tap(&:accept!)
    end
  end

  teardown { ActiveJob::Base.queue_adapter = @previous_adapter }

  def headers = { "Authorization" => "Bearer #{@token}" }
  def body = JSON.parse(response.body)

  def enqueue(manifest)
    post api_project_manifest_series_index_path(@project.public_id, manifest.id), params: { queue: true }, headers: headers, as: :json
    body["series"]
  end

  def started_ids = enqueued_jobs.select { |j| j["job_class"] == "SeriesExecutionJob" }.map { |j| j["arguments"].first }

  test "the first queued series starts at once; later ones wait in order" do
    a = enqueue(@a)
    assert_response :created
    assert_equal "pending", a["state"]
    assert_nil a["queue_position"]
    b = enqueue(@b)
    c = enqueue(@c)
    assert_equal [ "queued", 1 ], b.values_at("state", "queue_position")
    assert_equal [ "queued", 2 ], c.values_at("state", "queue_position")
    assert_equal [ a["id"] ], started_ids

    get api_project_series_queue_path(@project.public_id), headers: headers
    assert_response :success
    assert_equal [ a["id"] ], body["active"].map { |s| s["id"] }
    assert_equal [ b["id"], c["id"] ], body["queued"].map { |s| s["id"] }
    assert_equal "Queued plan", body["queued"].first.dig("manifest", "plan_title")
  end

  test "when a series ends, its job starts the next queued one" do
    a = enqueue(@a)
    b = enqueue(@b)
    # The first series is cancelled before it runs: its job returns at once and
    # still advances the queue.
    Experiments::Series.find_by!(public_id: a["id"]).update!(state: "cancelled")
    SeriesExecutionJob.perform_now(a["id"])
    assert_equal "pending", Experiments::Series.find_by!(public_id: b["id"]).state
    assert_includes started_ids, b["id"]
  end

  test "the recurring job resumes a stalled queue, starting at most one series" do
    enqueue(@a)
    b = enqueue(@b)
    c = enqueue(@c)
    Experiments::Series.where(state: %w[pending running]).update_all(state: "failed")
    SeriesQueueJob.perform_now
    SeriesQueueJob.perform_now
    assert_equal %w[pending queued], [ b, c ].map { |s| Experiments::Series.find_by!(public_id: s["id"]).state }
  end

  test "a queued series can be cancelled at once, and a manifest is queued only once" do
    enqueue(@a)
    b = enqueue(@b)
    post api_project_series_cancel_path(@project.public_id, b["id"]), headers: headers
    assert_equal "cancelled", body.dig("series", "state")

    enqueue(@c)
    post api_project_manifest_series_index_path(@project.public_id, @c.id), params: { queue: true }, headers: headers, as: :json
    assert_response :conflict
    assert_equal "series_active", body["error"]
  end
end
