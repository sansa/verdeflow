# The load generator's instructions for one attempt (#26), derived from the
# manifest's http_load 1.1.0 workload and the run's condition. The agent fetches
# this (GET /api/agent/attempts/:id/load_spec) instead of taking flags, so what
# runs is what the manifest says.
#
# - mode: "load" sends the request mix; "idle" (a baseline run) sends nothing
#   for the same warm-up and window, with the target running.
# - Request bodies are serialized here (JSON), so the agent sends bytes as-is.
module LoadSpec
  class NotApplicable < StandardError; end

  DEFAULT_TIMEOUT_S = 10

  def self.workload(manifest)
    workload = (manifest.content || {})["workload"]
    workload if workload.is_a?(Hash) && workload["kind"] == "http_load" && workload["schema_version"] == "1.1.0"
  end

  def self.for(run)
    content = run.manifest.content || {}
    workload = workload(run.manifest) or raise NotApplicable, "the manifest has no http_load 1.1.0 workload"
    config = workload["config"] || {}
    url = URI.parse(config.fetch("target_url"))
    base = url.path.to_s.chomp("/")
    {
      mode: run.condition == "baseline" ? "idle" : "load",
      warmup_s: content.dig("method", "warmup_s").to_f,
      duration_s: content.dig("method", "measurement_window_s").to_f,
      concurrency: config.fetch("concurrency"),
      timeout_s: (config["timeout_s"] || DEFAULT_TIMEOUT_S).to_f,
      target: { host: url.host, port: url.port || 80, base_path: base },
      requests: config.fetch("requests").map do |request|
        body = request.key?("body") ? JSON.generate(request["body"]) : nil
        { name: request["name"] || "#{request['method'] || 'GET'} #{request['path']}",
          method: request["method"] || "GET",
          path: "#{base}/#{request['path'].to_s.delete_prefix('/')}",
          headers: (request["headers"] || {}).to_a,
          body: body,
          weight: request["weight"] || 1 }
      end
    }
  end
end
