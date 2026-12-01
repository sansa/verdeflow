# Invokes the Python measurement CLI (apps/collector verdeflow_collector.measure)
# as a subprocess and returns its parsed {canonical_samples, result, acquisition}.
# This is the local single-host execution path for software-estimator runs; the
# distributed path uses agents/collectors on separate hosts.
require "open3"

class MeasureRunner
  class MeasurementError < StandardError; end

  # Repo root defaults to two levels above the Rails app (apps/control_plane).
  def self.repo_root
    ENV.fetch("VERDEFLOW_REPO_ROOT") { Rails.root.join("..", "..").cleanpath.to_s }
  end

  def self.python
    ENV.fetch("VERDEFLOW_PYTHON", "python3")
  end

  def self.run(spec)
    pythonpath = [
      File.join(repo_root, "apps", "collector", "src"),
      File.join(repo_root, "apps", "analysis", "src")
    ].join(File::PATH_SEPARATOR)

    out, err, status = Open3.capture3(
      { "PYTHONPATH" => pythonpath },
      python, "-m", "verdeflow_collector.measure",
      stdin_data: spec.to_json
    )
    unless status.success?
      raise MeasurementError, "measurement failed (#{status.exitstatus}): #{err.presence || out}"
    end

    JSON.parse(out)
  rescue JSON::ParserError => error
    raise MeasurementError, "measurement produced invalid output: #{error.message}"
  end
end
