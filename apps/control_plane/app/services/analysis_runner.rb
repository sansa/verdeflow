# Runs the energy analysis worker (apps/analysis verdeflow_analysis.cli) over a
# canonical-samples document's exact sealed bytes and returns the result
# document. Used when a remote agent uploads samples: the control plane computes
# the result itself rather than trusting a result computed on the agent's host.
require "open3"
require "tempfile"

class AnalysisRunner
  class AnalysisError < StandardError; end

  def self.run(canonical_bytes, run_id:, attempt_id:, window_s:, canonical_artifact_digest:)
    Tempfile.create([ "canonical", ".json" ]) do |file|
      file.binmode
      file.write(canonical_bytes)
      file.flush

      args = [ MeasureRunner.python, "-m", "verdeflow_analysis.cli", file.path,
        "--run-id", run_id.to_s, "--attempt-id", attempt_id.to_s,
        "--canonical-artifact-digest", canonical_artifact_digest ]
      args += [ "--window-s", window_s.to_s ] if window_s

      out, err, status = Open3.capture3(
        { "PYTHONPATH" => File.join(MeasureRunner.repo_root, "apps", "analysis", "src") }, *args
      )
      raise AnalysisError, "analysis failed (#{status.exitstatus}): #{err.presence || out}" unless status.success?

      JSON.parse(out).fetch("result")
    end
  rescue JSON::ParserError, KeyError => error
    raise AnalysisError, "analysis produced invalid output: #{error.message}"
  end
end
