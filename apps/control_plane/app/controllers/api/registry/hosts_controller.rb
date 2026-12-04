# Machines (hosts) in the lab registry. A slug becomes the stable reg:host/<slug>
# resource id a manifest and grant can reference. Adding a machine can issue its
# first device-agent token at once (shown once); when the agent connects it
# reports the machine's inventory, and its detected measurement sources become
# instruments automatically (Resources::SourceCatalog.sync!).
class Api::Registry::HostsController < Api::Registry::BaseController
  include Api::Registry::DeviceJson

  def show
    host = find_host
    refs = host.instruments.flat_map { |i| i.channels.map(&:resource_id) }
    render json: { host: host_json(host, last_seen_by_channel(refs)), can_manage: can_manage_registry? }
  end

  def create
    return unless authorize_lab_management!

    host = Resources::Host.create!(
      resource_id: "reg:host/#{params.require(:slug)}",
      role: params.require(:role),
      capabilities: params[:capabilities] || {}
    )
    body = { host: { resource_id: host.resource_id, slug: params[:slug], role: host.role, state: host.state } }
    if ActiveModel::Type::Boolean.new.cast(params[:issue_token])
      token, secret = Resources::HostToken.issue!(host: host, name: "#{params[:slug]} agent", created_by: Current.user)
      AuditEvent.record!(actor: Current.user, project: nil, action: "device_token:create", outcome: "allowed",
        resource: token, ip_address: request.remote_ip)
      body.merge!(token: Api::Registry::HostTokensController.token_json(token), secret: secret)
    end
    render json: body, status: :created
  rescue ActiveRecord::RecordInvalid => e
    render json: { error: "invalid_host", details: e.record.errors.full_messages }, status: :unprocessable_entity
  end

  # Adds a measurement source the device agent detected on this host as an
  # instrument with one available channel. Detected sources are added
  # automatically when the agent reports them; this re-adds one by hand.
  def commission_source
    return unless authorize_lab_management!

    host = find_host
    kind = params[:kind].to_s
    return render json: { error: "unknown_source" }, status: :unprocessable_entity unless Resources::SourceCatalog.kinds.include?(kind)

    detected = host.detected_sources.find { |s| s["kind"] == kind }
    return render json: { error: "source_not_detected" }, status: :unprocessable_entity unless detected && detected["available"]

    channel = Resources::SourceCatalog.commission!(host, kind)
    AuditEvent.record!(actor: Current.user, project: nil, action: "registry:commission_source", outcome: "allowed",
      resource: channel, ip_address: request.remote_ip)
    render json: { channel: { resource_id: channel.resource_id, state: channel.state, instrument: channel.instrument.resource_id } },
      status: :created
  end

  # Asks the device agent to report the host's inventory again (on its next
  # heartbeat, within about HEARTBEAT_INTERVAL_S).
  def refresh
    return unless authorize_lab_management!

    host = find_host
    host.update!(inventory_requested_at: Time.current)
    render json: { requested_at: host.inventory_requested_at, agent_online: host.agent_online? }, status: :accepted
  end

  # Takes the machine out of service: its tokens are revoked (the agent is
  # refused from its next heartbeat), unclaimed roles expire, and the machine,
  # its instruments, and channels are retired. Refused while a run holds one of
  # its channels. Its run history is kept.
  def decommission
    return unless authorize_lab_management!

    host = find_host
    channels = host.instruments.flat_map(&:channels)
    if Resources::ResourceClaim.active.where(resource_ref: channels.map(&:resource_id)).exists?
      return render json: { error: "machine_in_use" }, status: :conflict
    end

    Resources::Host.transaction do
      host.tokens.active.each(&:revoke!)
      host.agent_assignments.pending.update_all(state: "expired")
      channels.each { |c| c.transition_to!(:retired) unless c.state == "retired" }
      host.instruments.each { |i| i.update!(state: "retired") }
      host.update!(state: "retired")
    end
    AuditEvent.record!(actor: Current.user, project: nil, action: "registry:decommission", outcome: "allowed",
      resource: host, ip_address: request.remote_ip)
    render json: { host: { resource_id: host.resource_id, state: host.state } }
  end

  private
    def find_host
      Resources::Host.includes(:tokens, instruments: :channels).find_by!(resource_id: "reg:host/#{params[:slug]}")
    end
end
