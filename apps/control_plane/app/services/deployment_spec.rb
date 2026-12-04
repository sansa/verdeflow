# What a device agent needs to deploy a manifest's target (#65): a docker
# compose document (written as JSON, which compose reads as YAML), the
# readiness probe, and which registry logins to use. Tokens are not part of
# the stored spec: they are added when the agent claims the deployment.
#
# Each dependency with `added_latency_ms` gets a small helper container that
# shares its network namespace and adds that delay to its outgoing traffic
# (tc netem), so the target sees that much extra round-trip time to it.
module DeploymentSpec
  PROJECT = "verdeflow" # one stack per machine: a new deployment replaces the last
  LATENCY_HELPER = "docker.io/nicolaka/netshoot:v0.13" # has tc; multi-arch
  DEFAULT_READINESS_TIMEOUT_S = 180

  def self.build(manifest, client: RegistryClient.new)
    target = manifest.content.fetch("target")
    raise ArgumentError, "the manifest's target has no repository to deploy" if target["repository"].blank?

    services = {}
    deps = Array(target["dependencies"])
    deps.each do |dep|
      services[dep["name"]] = { "image" => "#{dep['repository']}@#{dep['image_ref']}", "environment" => dep["env"] || {},
                                "restart" => "no" }
    end
    helper = nil
    deps.select { |d| d["added_latency_ms"].to_f.positive? }.each do |dep|
      helper ||= pinned_helper(client)
      delay = dep["added_latency_ms"].to_f
      services["#{dep['name']}-latency"] = {
        "image" => helper, "network_mode" => "service:#{dep['name']}", "cap_add" => [ "NET_ADMIN" ],
        "depends_on" => [ dep["name"] ], "restart" => "no", "entrypoint" => [ "sh", "-c" ],
        "command" => [ "tc qdisc replace dev eth0 root netem delay #{format('%g', delay)}ms && sleep infinity" ]
      }
    end
    app = { "image" => "#{target['repository']}@#{target['image_ref']}", "environment" => target["env"] || {},
            "ports" => Array(target["ports"]).map { |p| "#{p}:#{p}" }, "restart" => "no" }
    app["entrypoint"] = target["command"] if target["command"].present?
    app["command"] = target["args"] if target["args"].present?
    app["working_dir"] = target["workdir"] if target["workdir"].present?
    app["depends_on"] = deps.map { |d| d["name"] } if deps.any?
    if (limits = target["limits"]).is_a?(Hash)
      app["cpus"] = limits["cpu_cores"] if limits["cpu_cores"]
      app["mem_limit"] = "#{limits['memory_mb']}m" if limits["memory_mb"]
      app["pids_limit"] = limits["pids"] if limits["pids"]
    end
    services["app"] = app

    repositories = [ target["repository"], *deps.map { |d| d["repository"] } ]
    {
      "project_name" => PROJECT,
      "compose" => { "name" => PROJECT, "services" => services },
      "readiness" => readiness(target),
      "stop_grace_s" => target.dig("stop", "grace_s") || 30,
      "credential_ids" => repositories.filter_map { |r| TargetPinning.credential_for(manifest.plan.project, r)&.public_id }.uniq
    }
  end

  # The registry logins (with their tokens) a claimed deployment needs.
  def self.logins(spec, project)
    Experiments::RegistryCredential.where(project: project, public_id: spec["credential_ids"]).filter_map do |c|
      token = c.readable_token or next
      c.update_column(:last_used_at, Time.current)
      { "registry" => c.registry == "docker.io" ? "registry-1.docker.io" : c.registry, "username" => c.username, "token" => token }
    end
  end

  def self.readiness(target)
    probe = target["readiness"]
    return probe.merge("timeout_s" => probe["timeout_s"] || DEFAULT_READINESS_TIMEOUT_S) if probe.is_a?(Hash)

    port = Array(target["ports"]).first
    port ? { "kind" => "tcp", "port" => port, "timeout_s" => DEFAULT_READINESS_TIMEOUT_S, "interval_s" => 2 } : nil
  end

  def self.pinned_helper(client)
    ref = RegistryClient::Reference.parse(LATENCY_HELPER)
    ref.pinned(client.digest(ref))
  rescue RegistryClient::Error
    LATENCY_HELPER # still usable; recorded unpinned
  end
end
