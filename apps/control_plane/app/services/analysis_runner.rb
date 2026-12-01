# Runs the energy analysis worker (apps/analysis verdeflow_analysis.cli) over a
# canonical-samples document's exact sealed bytes and returns the result
# document. Used when a remote agent uploads samples: the control plane computes
# the result itself rather than trusting a result computed on the agent's host.
require "open3"
require "tempfile"

class AnalysisRunner
  class AnalysisError < StandardError; end

  # acquisition: the collector's verdict ({outcome, flags, failure}); the result
  # is never better than it (meter adapter contract, #33).
  # window_offsets: [start_s, end_s] of the measured window relative to the
  # stream's t0 (coordinated runs); the analysis integrates only inside it.
  def self.run(canonical_bytes, run_id:, attempt_id:, window_s:, canonical_artifact_digest:, acquisition: nil,
               window_offsets: nil)
    Tempfile.create([ "canonical", ".json" ]) do |file|
      file.binmode
      file.write(canonical_bytes)
      file.flush

      args = [ MeasureRunner.python, "-m", "verdeflow_analysis.cli", file.path,
        "--run-id", run_id.to_s, "--attempt-id", attempt_id.to_s,
        "--canonical-artifact-digest", canonical_artifact_digest ]
      args += [ "--window-s", window_s.to_s ] if window_s
      if window_offsets
        args += [ "--window-start-s", window_offsets[0].to_s, "--window-end-s", window_offsets[1].to_s ]
      end
      acquisition_file = write_acquisition(acquisition)
      args += [ "--acquisition", acquisition_file.path ] if acquisition_file

      out, err, status = Open3.capture3(
        { "PYTHONPATH" => File.join(MeasureRunner.repo_root, "apps", "analysis", "src") }, *args
      )
      raise AnalysisError, "analysis failed (#{status.exitstatus}): #{err.presence || out}" unless status.success?

      JSON.parse(out).fetch("result")
    ensure
      acquisition_file&.close!
    end
  rescue JSON::ParserError, KeyError => error
    raise AnalysisError, "analysis produced invalid output: #{error.message}"
  end

  def self.write_acquisition(acquisition)
    return nil unless acquisition.is_a?(Hash)

    file = Tempfile.new([ "acquisition", ".json" ])
    file.write(JSON.generate(acquisition.slice("outcome", "flags", "failure")))
    file.flush
    file
  end
end
