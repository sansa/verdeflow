# The always-on device agent's heartbeat (`vf-agent --daemon`, #35 first
# slice). The agent presents its host's device token (Bearer vfdev_…), reports
# what it is (version, arch, hostname, running roles), and receives the
# participant roles queued for its host. Each pending assignment is claimed
# here: its attempt grant is issued now and returned once, so no grant secret
# is ever stored. An assignment whose attempt has already concluded, or whose
# lease is fenced, is expired instead.
#
# The agent also sends the host's inventory (OS, kernel, CPU, RAM, board,
# firmware, detected measurement sources) when it starts, about hourly, and
# when the reply says `refresh_inventory` (requested from the Devices page).
class Api::Agent::DevicesController < Api::Agent::BaseController
  INFO_KEYS = %w[version arch os hostname running capabilities].freeze
  MAX_INFO_BYTES = 4_096
  MAX_INVENTORY_BYTES = 32_768
  # A host in these states is not given work.
  IDLE_STATES = %w[maintenance quarantined retired].freeze

  def heartbeat
    token = Resources::HostToken.authenticate(grant_secret)
    return render json: { error: "invalid_device_token" }, status: :unauthorized unless token

    host = token.host
    now = Time.current
    token.update_column(:last_used_at, now)
    attributes = { agent_last_seen_at: now, agent_info: agent_info.merge("ip" => request.remote_ip) }
    attributes.merge!(inventory: inventory, inventory_at: now) if inventory
    # A newly added machine is in service once its agent connects.
    attributes[:state] = "available" if %w[planned commissioning].include?(host.state)
    host.update!(attributes)
    # The sources it detected become (or stop being) instruments automatically.
    Resources::SourceCatalog.sync!(host) if inventory
    idle = IDLE_STATES.include?(host.state)
    assignments = idle ? [] : claim_assignments!(host, now)
    deployments = idle ? [] : claim_deployments!(host, now)

    render json: { machine_identity: host.resource_id, heartbeat_interval_s: Resources::Host::HEARTBEAT_INTERVAL_S,
                   refresh_inventory: host.inventory_refresh_due?, assignments: assignments, deployments: deployments }
  end

  # POST /api/agent/device/deployments/:deployment_id: the agent reports a
  # deployment's progress: deploying, then ready or failed (with why and what
  # ran: image digests, container states, a log tail).
  def deployment_report
    token = Resources::HostToken.authenticate(grant_secret)
    return render json: { error: "invalid_device_token" }, status: :unauthorized unless token

    deployment = Experiments::Deployment.find_by!(public_id: params[:deployment_id], machine_identity: token.host.resource_id)
    state = params.require(:state)
    return render json: { error: "invalid_state" }, status: :unprocessable_entity unless %w[deploying ready failed].include?(state)
    return render json: { error: "deployment_finished", state: deployment.state }, status: :conflict if deployment.finished?

    report = params.to_unsafe_h["report"]
    report = {} unless report.is_a?(Hash) && JSON.generate(report).bytesize <= MAX_INVENTORY_BYTES
    deployment.update!(state: state, report: deployment.report.merge(report), error: params[:error].to_s.truncate(2_000).presence,
      finished_at: state == "deploying" ? nil : Time.current)
    render json: { deployment: { id: deployment.public_id, state: deployment.state } }
  end

  private
    def agent_info
      raw = params.to_unsafe_h["info"]
      info = raw.is_a?(Hash) ? raw.slice(*INFO_KEYS) : {}
      JSON.generate(info).bytesize > MAX_INFO_BYTES ? {} : info
    end

    def inventory
      return @inventory if defined?(@inventory)

      raw = params.to_unsafe_h["inventory"]
      @inventory = raw.is_a?(Hash) && JSON.generate(raw).bytesize <= MAX_INVENTORY_BYTES ? raw : nil
    end

    # Pending deployments for this machine: claimed now, with the registry
    # logins (tokens) they need; the agent uses them for the pull only.
    def claim_deployments!(host, now)
      claimed = []
      Experiments::Deployment.transaction do
        Experiments::Deployment.pending.where(machine_identity: host.resource_id).lock.order(:id).each do |deployment|
          deployment.update!(state: "deploying", claimed_at: now)
          claimed << deployment.spec.slice("project_name", "compose", "readiness", "stop_grace_s")
            .merge("id" => deployment.public_id, "logins" => DeploymentSpec.logins(deployment.spec, deployment.manifest.plan.project))
        end
      end
      claimed
    end

    def claim_assignments!(host, now)
      claimed = []
      Resources::AgentAssignment.transaction do
        host.agent_assignments.pending.lock.order(:id).each do |assignment|
          attempt = Experiments::Attempt.find_by(public_id: assignment.attempt_ref)
          unless attempt && %w[pending running].include?(attempt.state) && !assignment.lease.fenced?(at: now)
            assignment.update!(state: "expired")
            next
          end

          grant, secret = RunStarter.issue_grant!(assignment.lease, machine_identity: host.resource_id,
            role: assignment.role, attempt_ref: assignment.attempt_ref, resource_refs: assignment.resource_refs)
          assignment.update!(state: "claimed", claimed_at: now)
          AuditEvent.record!(actor: nil, project: attempt.run.manifest.plan.project, action: "grant:issue",
            outcome: "allowed", resource: grant, ip_address: request.remote_ip)
          claimed << { attempt: assignment.attempt_ref, role: assignment.role, grant: secret,
                       ready_timeout_s: assignment.ready_timeout_s }
        end
      end
      claimed
    end
end
