# Commission an instrument on a host (reg:instrument/<slug>). Calibration metadata
# is retained verbatim as declared at commissioning time.
class Api::Registry::InstrumentsController < Api::Registry::BaseController
  def create
    return unless authorize_lab_management!

    host = Resources::Host.find_by!(resource_id: params.require(:host_resource_id))
    instrument = host.instruments.create!(
      resource_id: "reg:instrument/#{params.require(:slug)}",
      model: params.require(:model), serial: params[:serial], driver: params[:driver].presence,
      calibration: params[:calibration], connection: connection_param
    )
    render json: { instrument: { resource_id: instrument.resource_id, model: instrument.model,
      serial: instrument.serial, driver: instrument.driver, connection: instrument.connection,
      state: instrument.state } }, status: :created
  end

  private
    # e.g. {"i2c_bus": 1, "address": 64} for an INA260; validated by the model.
    def connection_param
      value = params.to_unsafe_h["connection"]
      value.is_a?(Hash) ? value.slice(*Resources::Instrument::CONNECTION_FIELDS) : (value.nil? ? {} : value)
  end
end
