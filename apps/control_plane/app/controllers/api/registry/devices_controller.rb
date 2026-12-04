# Read model for the Devices list: every machine (host) with its device agent,
# inventory, instruments, and channels. A machine's own page uses
# GET /registry/hosts/:slug.
class Api::Registry::DevicesController < Api::Registry::BaseController
  include Api::Registry::DeviceJson

  def index
    hosts = Resources::Host.includes(:tokens, instruments: :channels).order(:resource_id)
    seen = last_seen_by_channel
    render json: { hosts: hosts.map { |host| host_json(host, seen) }, can_manage: can_manage_registry? }
  end
end
