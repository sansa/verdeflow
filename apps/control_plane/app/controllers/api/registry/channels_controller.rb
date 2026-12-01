# Commission a measurement channel on an instrument (reg:channel/<slug>) with its
# capability descriptor, and drive its commissioning lifecycle. A channel is only
# referenceable by a manifest once it reaches "available".
class Api::Registry::ChannelsController < Api::Registry::BaseController
  def create
    return unless authorize_lab_management!

    instrument = Resources::Instrument.find_by!(resource_id: params.require(:instrument_resource_id))
    channel = instrument.channels.create!(
      resource_id: "reg:channel/#{params.require(:slug)}",
      capability: capability_param
    )
    render json: { channel: channel_json(channel) }, status: :created
  end

  # Drives the commissioning state machine (planned -> commissioning -> available
  # -> maintenance/quarantined/retired). Identified by resource_id in the body so
  # the reg:channel/<slug> reference never has to be URL-escaped.
  def transition
    return unless authorize_lab_management!

    channel = Resources::Channel.find_by!(resource_id: params.require(:resource_id))
    channel.transition_to!(params.require(:state))
    AuditEvent.record!(actor: Current.user, project: nil, action: "channel:transition",
      outcome: "allowed", resource: channel, ip_address: request.remote_ip)
    render json: { channel: channel_json(channel) }
  end

  private
    def capability_param
      params.require(:capability).permit!.to_h
    end

    def channel_json(channel)
      cap = channel.capability || {}
      { resource_id: channel.resource_id, state: channel.state, version: channel.version,
        measurement_class: cap["measurement_class"], observable: cap["observable"], boundary: cap["boundary"] }
    end
end
