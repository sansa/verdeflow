require "test_helper"
require "zip"

# The manifest raw-data export: a ZIP with manifest.json, runs.csv, and per run
# its result documents and retained samples, marking runs whose bytes were not
# retained or no longer match their sealed digest.
class ManifestExportTest < ActionDispatch::IntegrationTest
  setup do
    @viewer = User.create!(email_address: "export-viewer@example.test", password: "a-very-long-secret")
    @project = Project.create!(name: "Export lab")
    Membership.create!(user: @viewer, project: @project, role: "viewer")
    _, @read = PersonalAccessToken.issue!(user: @viewer, project: @project, name: "Viewer",
      scopes: %w[experiments:read artifacts:read], expires_at: 1.day.from_now)
    _, @no_artifacts = PersonalAccessToken.issue!(user: @viewer, project: @project, name: "No artifacts",
      scopes: %w[experiments:read], expires_at: 1.day.from_now)

    @manifest = Experiments::Plan.create!(project: @project, title: "First real RAPL run")
      .manifests.create!(revision: 1, schema_version: "0.1.0",
        content: { "method" => { "measurement_window_s" => 5 }, "measurement" => { "instruments" => [ { "kind" => "rapl" } ] } })
    @manifest.accept!

    @retained = measured_run(1, energy: 10.0, store: true)
    @legacy = measured_run(2, energy: 12.0, store: false)
    @tampered = measured_run(3, energy: 11.0, store: true)
    tamper!(@tampered)
    @manifest.start_repetition!(index: 4).start_attempt! # no result yet
  end

  def canonical(energy)
    { "schema_version" => "0.1.0", "stream" => { "boundary" => "component_rapl" },
      "samples" => [ { "t" => 0.0, "value" => 100.0 }, { "t" => 5.0, "value" => 100.0 + energy } ] }
  end

  # store: false simulates a run sealed before evidence bytes were retained.
  def measured_run(index, energy:, store:)
    run = @manifest.start_repetition!(index: index)
    attempt = run.start_attempt!
    attempt.transition_to!(:running)
    artifact =
      if store
        MeasurementEvidence.seal_canonical!(run: run, attempt: attempt, canonical: canonical(energy)).first
      else
        bytes = JSON.generate(canonical(energy))
        digest = Digest::SHA256.hexdigest(bytes)
        run.artifacts.create!(kind: "canonical_samples", attempt: attempt, expected_bytes: bytes.bytesize,
          expected_sha256: digest, storage_key: "artifacts/#{SecureRandom.uuid}").seal!(byte_size: bytes.bytesize, sha256: digest)
      end
    Experiments::Result.ingest!(attempt: attempt, artifact: artifact, document: {
      "measurement_outcome" => "valid", "measurement_class" => "software_estimated", "observable" => "energy_counter",
      "boundary" => "component_rapl", "gross_energy_j" => energy, "coverage" => { "known" => true, "fraction" => 1.0 },
      "window" => { "duration_s" => 5 }, "provenance" => { "analysis_method" => "energy-v0.1", "analysis_version" => "0.1.0" }
    })
    attempt.transition_to!(:succeeded)
    run.transition_to!(:finished)
    run
  end

  def tamper!(run)
    path = EvidenceStore.path_for(run.artifacts.first.storage_key)
    File.chmod(0o644, path)
    File.write(path, "{}")
  end

  def export(token)
    get export_api_project_manifest_path(@project.public_id, @manifest.id), headers: { "Authorization" => "Bearer #{token}" }
  end

  def entries
    files = {}
    Zip::InputStream.open(StringIO.new(response.body)) do |zip|
      while (entry = zip.get_next_entry)
        files[entry.name] = zip.read
      end
    end
    files
  end

  def dir(run) = "runs/run-#{run.repetition_index.to_s.rjust(3, '0')}-#{run.public_id[0, 8]}"

  test "exports the manifest, a runs summary, results, and retained samples" do
    export(@read)
    assert_response :success
    assert_equal "application/zip", response.media_type
    assert_match(/verdeflow-first-real-rapl-run-manifest-1\.zip/, response.headers["Content-Disposition"])

    files = entries
    assert_includes files.keys, "README.txt"
    assert_equal 1, JSON.parse(files["manifest.json"]).dig("manifest", "revision")
    assert_equal({ "method" => { "measurement_window_s" => 5 }, "measurement" => { "instruments" => [ { "kind" => "rapl" } ] } },
      JSON.parse(files["manifest.json"]).dig("manifest", "content"))

    retained = JSON.parse(files.fetch("#{dir(@retained)}/canonical_samples.json"))
    assert_equal canonical(10.0), retained
    assert_includes files.keys, "#{dir(@retained)}/result-energy-v0.1@0.1.0.json"
    assert_not files.key?("#{dir(@legacy)}/canonical_samples.json")
    assert_not files.key?("#{dir(@tampered)}/canonical_samples.json"), "mismatched bytes are not exported"

    rows = CSV.parse(files["runs.csv"], headers: true)
    assert_equal %w[1 2 3 4], rows.map { |r| r["run_number"] }
    assert_equal %w[retained not_retained integrity_mismatch none], rows.map { |r| r["canonical_samples"] }
    assert_equal "10.0", rows[0]["gross_energy_j"]
    assert_equal "2.0", rows[0]["mean_power_w"]
    assert_equal "valid", rows[0]["measurement_outcome"]
    assert_nil rows[3]["measurement_outcome"]
    assert_equal 1, AuditEvent.where(action: "manifest:export").count
  end

  test "requires artifacts:read (denied without disclosure, nothing exported)" do
    export(@no_artifacts)
    assert_response :not_found
    assert_equal 0, AuditEvent.where(action: "manifest:export").count
  end

  test "another project's manifest is not exported" do
    other = User.create!(email_address: "export-other@example.test", password: "a-very-long-secret")
    other_project = Project.create!(name: "Other")
    Membership.create!(user: other, project: other_project, role: "researcher")
    _, token = PersonalAccessToken.issue!(user: other, project: other_project, name: "Other",
      scopes: %w[experiments:read artifacts:read], expires_at: 1.day.from_now)
    get export_api_project_manifest_path(other_project.public_id, @manifest.id), headers: { "Authorization" => "Bearer #{token}" }
    assert_response :not_found
  end
end
