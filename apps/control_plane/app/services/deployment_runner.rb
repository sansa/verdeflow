# Deploys a manifest's target on its target machine and, for a series, waits
# until it is ready (#65). The deployment is queued for the machine's device
# agent, which claims it on its next heartbeat.
class DeploymentRunner
  class Error < StandardError; end
  TIMEOUT = 20.minutes
  POLL_S = 2

  def self.deployable?(manifest) = manifest.content.is_a?(Hash) && manifest.content.dig("target", "repository").present?

  # Queues a deployment (replacing any still pending for that machine).
  def self.start!(manifest, series: nil, requested_by: nil)
    machine = manifest.content.dig("resources", "target")
    raise Error, "the manifest names no target machine (resources.target)" if machine.blank?

    host = Resources::Host.find_by(resource_id: machine)
    raise Error, "#{machine} has no device agent to deploy with" unless host&.device_agent?

    spec = DeploymentSpec.build(manifest)
    Experiments::Deployment.where(machine_identity: machine, state: "pending").update_all(state: "expired", finished_at: Time.current)
    Experiments::Deployment.create!(manifest: manifest, series: series, machine_identity: machine, spec: spec,
      requested_by_id: requested_by&.id)
  end

  # Waits until the deployment is ready (returns it) or raises with why not.
  def self.wait!(deployment, timeout: TIMEOUT)
    deadline = Time.current + timeout
    loop do
      deployment.reload
      return deployment if deployment.state == "ready"
      raise Error, "deployment failed: #{deployment.error}" if deployment.state == "failed"
      raise Error, "deployment was replaced or expired" if deployment.state == "expired"

      if Time.current > deadline
        deployment.update!(state: "failed", error: "timed out after #{timeout.inspect} (#{deployment.claimed_at ? 'deploying' : 'never picked up by the machine'})",
          finished_at: Time.current)
        raise Error, "deployment failed: #{deployment.error}"
      end
      sleep POLL_S
    end
  end
end
