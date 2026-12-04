# Read model for the Devices page: the commissioned host -> instrument -> channel
# tree, each with its state, plus the most recent authorized agent contact
# ("last seen") for every channel derived from attempt grants that reference it.
class Api::Registry::DevicesController < Api::Registry::BaseController
  def index
    hosts = Resources::Host.includes(:tokens, instruments: :channels).order(:resource_id)
    seen = last_seen_by_channel
    render json: {
      hosts: hosts.map { |host| host_json(host, seen) },
      can_manage: Current.personal_access_token.nil? && (Current.user.system_admin? || Current.user.lab_operator?)
    }
  end

  private
    # resource_ref (channel) -> { at:, machine_identity: } for the latest contact.
    def last_seen_by_channel
      seen = {}
      Resources::AttemptGrant.where.not(last_seen_at: nil).order(:last_seen_at).find_each do |grant|
        grant.resource_refs.each do |ref|
          seen[ref] = { at: grant.last_seen_at, machine_identity: grant.machine_identity }
        end
      end
      seen
    end

    def host_json(host, seen)
      { resource_id: host.resource_id, role: host.role, state: host.state, agent: agent_json(host),
        instruments: host.instruments.sort_by(&:resource_id).map { |i| instrument_json(i, seen) } }
    end

    # The device agent (vf-agent --daemon): online while it heartbeats, what it
    # last reported, and its tokens (metadata only; a secret is shown once).
    def agent_json(host)
      { online: host.agent_online?, last_seen_at: host.agent_last_seen_at, info: host.agent_info,
        heartbeat_interval_s: Resources::Host::HEARTBEAT_INTERVAL_S,
        inventory: host.inventory, inventory_at: host.inventory_at,
        refresh_pending: host.inventory_requested_at.present? && host.inventory_refresh_due?,
        tokens: host.tokens.sort_by(&:id).map { |t| Api::Registry::HostTokensController.token_json(t) } }
    end

    def instrument_json(instrument, seen)
      { resource_id: instrument.resource_id, model: instrument.model, serial: instrument.serial,
        driver: instrument.driver, connection: instrument.connection, state: instrument.state,
        channels: instrument.channels.sort_by(&:resource_id).map { |c| channel_json(c, seen) } }
    end

    def channel_json(channel, seen)
      cap = channel.capability || {}
      contact = seen[channel.resource_id]
      { resource_id: channel.resource_id, state: channel.state, version: channel.version,
        measurement_class: cap["measurement_class"], observable: cap["observable"], boundary: cap["boundary"],
        last_seen_at: contact&.dig(:at), last_seen_by: contact&.dig(:machine_identity) }
    end
end
