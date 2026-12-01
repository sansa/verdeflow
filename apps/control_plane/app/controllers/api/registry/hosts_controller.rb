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
end
