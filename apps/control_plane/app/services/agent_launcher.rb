# Runs one coordinated attempt's participants as local vf-agent processes on the
# control-plane host (the "local lab" mode of a series, #26): collector, target,
# and load generator, each presenting its own grant. Grants travel in the
# VF_AGENT_GRANT environment variable, not argv, so they do not appear in `ps`.
#
# This is for a lab where every participant is this machine (a laptop measuring
# a local container). Separate hosts run vf-agent themselves with their grants.
class AgentLauncher
  class Unavailable < StandardError; end

  STOP_SLACK_S = 120 # beyond the collector's acquisition before agents are killed

  def self.binary
    ENV.fetch("VERDEFLOW_AGENT_BIN") { File.join(MeasureRunner.repo_root, "apps", "agent", "target", "debug", "vf-agent") }
  end

  def self.available? = File.executable?(binary)

  # Control plane address the agents report to.
  def self.endpoint
    host, port = ENV.fetch("VERDEFLOW_AGENT_CONTROL_PLANE", "127.0.0.1:3000").split(":")
    [ host, (port || 3000).to_s ]
  end

  def initialize(started, log_dir:)
    @started = started
    @log_dir = log_dir
  end

  # Spawns every participant, waits for all to exit (or kills them after the
  # deadline), and returns {role => exit status or "killed"}.
  def run!
    raise Unavailable, "vf-agent not found at #{self.class.binary} (build apps/agent or set VERDEFLOW_AGENT_BIN)" unless self.class.available?

    FileUtils.mkdir_p(@log_dir)
    acquisition = ManifestSpec.acquisition_s(@started.run.manifest, run: @started.run)
    pids = ordered_grants.to_h do |grant, secret|
      pid = Process.spawn({ "VF_AGENT_GRANT" => secret, "VERDEFLOW_PYTHON" => MeasureRunner.python },
        *command(grant, acquisition), out: log(grant.role), err: [ :child, :out ], pgroup: true)
      sleep 0.5 if grant.role == "collector" # let acquisition begin first; the others wait for it anyway
      [ grant.role, pid ]
    end
    wait_all(pids, deadline: Process.clock_gettime(Process::CLOCK_MONOTONIC) + acquisition + STOP_SLACK_S)
  end

  private
    def ordered_grants
      order = %w[collector target load_generator]
      @started.grants.sort_by { |grant, _| order.index(grant.role) || 9 }
    end

    def command(grant, acquisition)
      host, port = self.class.endpoint
      base = [ self.class.binary, "--host", host, "--port", port, "--attempt", @started.attempt.public_id,
               "--machine", grant.machine_identity, "--ready-timeout", (acquisition + 60).round.to_s,
               "--heartbeat-interval", "5" ]
      case grant.role
      when "collector" then base + [ "--measure", "--repo-root", MeasureRunner.repo_root ]
      when "target" then base + [ "--workload-seconds", "0" ] # marks the target running; the service is external
      when "load_generator" then base + [ "--load-generator" ]
      else base
      end
    end

    def log(role) = File.join(@log_dir, "#{@started.run.public_id}-#{role}.log")

    def wait_all(pids, deadline:)
      statuses = {}
      until pids.empty?
        pids.each do |role, pid|
          done = Process.wait(pid, Process::WNOHANG)
          next unless done

          statuses[role] = $?.exitstatus
          pids = pids.except(role)
        end
        if Process.clock_gettime(Process::CLOCK_MONOTONIC) > deadline
          pids.each do |role, pid|
            Process.kill("TERM", -pid) rescue nil # its process group
            statuses[role] = "killed"
          end
          sleep 2
          pids.each_value { |pid| (Process.kill("KILL", -pid) rescue nil) && (Process.wait(pid) rescue nil) }
          break
        end
        sleep 0.5
      end
      statuses
    end
end
