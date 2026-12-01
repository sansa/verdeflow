# Commission an instrument on a host (reg:instrument/<slug>). Calibration metadata
# is retained verbatim as declared at commissioning time.
class Api::Registry::InstrumentsController < Api::Registry::BaseController
  def create
    return unless authorize_lab_management!

    host = Resources::Host.find_by!(resource_id: params.require(:host_resource_id))
    instrument = host.instruments.create!(
      resource_id: "reg:instrument/#{params.require(:slug)}",
      model: params.require(:model), serial: params[:serial], driver: params[:driver],
      calibration: params[:calibration]
    )
    render json: { instrument: { resource_id: instrument.resource_id, model: instrument.model,
      serial: instrument.serial, driver: instrument.driver, state: instrument.state } }, status: :created
  end
end
