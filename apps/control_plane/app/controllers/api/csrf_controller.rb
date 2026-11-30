class Api::CsrfController < Api::BaseController
  skip_before_action :authenticate_request

  def show
    render json: { csrf_token: form_authenticity_token }
  end
end
