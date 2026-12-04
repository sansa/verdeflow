# Commission an acquisition/target host into the registry. A slug becomes the
# stable reg:host/<slug> resource id a manifest and grant can reference.
class Api::Registry::HostsController < Api::Registry::BaseController
  def create
    return unless authorize_lab_management!

    host = Resources::Host.create!(
      resource_id: "reg:host/#{params.require(:slug)}",
      role: params.require(:role),
      capabilities: params[:capabilities] || {}
    )
    render json: { host: { resource_id: host.resource_id, role: host.role, state: host.state } }, status: :created
  end

  # Adds a measurement source the device agent detected on this host as an
  # instrument with one available channel, so manifests can measure with it.
  def commission_source
    return unless authorize_lab_management!

    host = Resources::Host.find_by!(resource_id: "reg:host/#{params[:slug]}")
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

    host = Resources::Host.find_by!(resource_id: "reg:host/#{params[:slug]}")
    host.update!(inventory_requested_at: Time.current)
    render json: { requested_at: host.inventory_requested_at, agent_online: host.agent_online? }, status: :accepted
  end
end
