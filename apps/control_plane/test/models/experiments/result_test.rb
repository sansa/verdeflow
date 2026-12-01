require "test_helper"

class Experiments::ResultTest < ActiveSupport::TestCase
  setup do
    project = Project.create!(name: "Result lab")
    manifest = Experiments::Plan.create!(project: project, title: "Plan")
      .manifests.create!(revision: 1, schema_version: "0.1.0", content: { "x" => 1 })
    manifest.accept!
    @run = manifest.start_repetition!(index: 1)
    @attempt = @run.start_attempt!
  end

  def doc(version: "0.1.0", gross: 100.0, outcome: "valid", klass: "simulated")
    {
      "schema_version" => "0.1.0", "protocol_version" => "v0.1",
      "measurement_outcome" => outcome, "measurement_class" => klass,
      "observable" => "power", "boundary" => "process_estimate", "gross_energy_j" => gross,
      "provenance" => { "analysis_method" => "energy-v0.1", "analysis_version" => version }
    }
  end

  test "ingest binds the result to the run and attempt and extracts fields" do
    result, created = Experiments::Result.ingest!(attempt: @attempt, document: doc)
    assert created
    assert_equal @run, result.run
    assert_equal @attempt, result.attempt
    assert_equal "valid", result.measurement_outcome
    assert_equal "simulated", result.measurement_class
    assert_equal 100.0, result.gross_energy_j
    assert_equal "0.1.0", result.analysis_version
    assert_match(/\A[0-9a-f]{64}\z/, result.content_sha256)
  end

  test "re-ingesting an identical result is idempotent" do
    first, = Experiments::Result.ingest!(attempt: @attempt, document: doc)
    second, created = Experiments::Result.ingest!(attempt: @attempt, document: doc)
    assert_not created
    assert_equal first, second
    assert_equal 1, @attempt.run.results.count
  end

  test "a conflicting document for an existing analysis version is rejected" do
    Experiments::Result.ingest!(attempt: @attempt, document: doc(gross: 100.0))
    assert_raises(Experiments::Result::VersionConflict) do
      Experiments::Result.ingest!(attempt: @attempt, document: doc(gross: 250.0))
    end
    assert_equal 100.0, @run.results.sole.gross_energy_j
  end

  test "a new analysis version is persisted without overwriting the prior version" do
    Experiments::Result.ingest!(attempt: @attempt, document: doc(version: "0.1.0", gross: 100.0))
    Experiments::Result.ingest!(attempt: @attempt, document: doc(version: "0.2.0", gross: 110.0))
    versions = @run.results.order(:analysis_version).pluck(:analysis_version, :gross_energy_j)
    assert_equal [ [ "0.1.0", 100.0 ], [ "0.2.0", 110.0 ] ], versions
  end

  test "a failed result carries no energy" do
    result, = Experiments::Result.ingest!(attempt: @attempt, document: doc(outcome: "failed", gross: nil))
    assert_equal "failed", result.measurement_outcome
    assert_nil result.gross_energy_j
  end
end
