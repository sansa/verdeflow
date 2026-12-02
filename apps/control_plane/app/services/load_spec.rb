# The load generator's instructions for one attempt (#26), derived from the
# manifest's http_load 1.1.0 workload and the run's condition. The agent fetches
# this (GET /api/agent/attempts/:id/load_spec) instead of taking flags, so what
# runs is what the manifest says.
#
# - mode: "load" sends the request mix; "idle" (a baseline run) sends nothing
#   for the same warm-up and window, with the target running.
# - Request bodies are serialized here (JSON), so the agent sends bytes as-is.
# - rate_rps (1.2.0): a fixed total rate (open loop); nil for a closed loop.
# - A per-request profile run (run.request_index) sends only that request.
# - A prime run sends the whole mix for method.series_warmup_s, without its own
#   warm-up: it is the series' warm-up.
module LoadSpec
  VERSIONS = %w[1.1.0 1.2.0].freeze
  class NotApplicable < StandardError; end

  DEFAULT_TIMEOUT_S = 10

  def self.workload(manifest)
    workload = (manifest.content || {})["workload"]
    workload if workload.is_a?(Hash) && workload["kind"] == "http_load" && VERSIONS.include?(workload["schema_version"])
  end

  def self.for(run)
    content = run.manifest.content || {}
    workload = workload(run.manifest) or raise NotApplicable, "the manifest has no http_load 1.1.0+ workload"
    config = workload["config"] || {}
    url = URI.parse(config.fetch("target_url"))
    base = url.path.to_s.chomp("/")
    {
      mode: run.condition == "baseline" ? "idle" : "load",
      warmup_s: run.condition == "prime" ? 0.0 : content.dig("method", "warmup_s").to_f,
      duration_s: run.condition == "prime" ? content.dig("method", "series_warmup_s").to_f : content.dig("method", "measurement_window_s").to_f,
      concurrency: config.fetch("concurrency"),
      timeout_s: (config["timeout_s"] || DEFAULT_TIMEOUT_S).to_f,
      rate_rps: config["rate_rps"]&.to_f,
      request_index: run.request_index,
      target: { host: url.host, port: url.port || 80, base_path: base },
      requests: requests_for(run, config.fetch("requests")).map do |request|
        body = request.key?("body") ? JSON.generate(request["body"]) : nil
        { name: request_name(request),
          method: request["method"] || "GET",
          path: "#{base}/#{request['path'].to_s.delete_prefix('/')}",
          headers: (request["headers"] || {}).to_a,
          body: body,
          weight: request["weight"] || 1 }
      end
    }
  end

  # The whole mix, or for a per-request profile run only its request.
  def self.requests_for(run, requests)
    return requests if run.request_index.nil?

    request = requests[run.request_index] or raise NotApplicable, "the run's request #{run.request_index} is not in the mix"
    [ request.merge("weight" => 1) ]
  end

  # A request's display name: its own, or "METHOD path".
  def self.request_name(request)
    request["name"].presence || "#{request['method'] || 'GET'} #{request['path']}"
  end
end
