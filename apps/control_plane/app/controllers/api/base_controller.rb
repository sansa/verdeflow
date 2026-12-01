class Api::BaseController < ActionController::API
  include ActionController::Cookies
  include ActionController::RequestForgeryProtection

  protect_from_forgery with: :exception, unless: :bearer_token_request?
  before_action :authenticate_request

  rescue_from ActionController::InvalidAuthenticityToken do
    render json: { error: "invalid_csrf_token" }, status: :forbidden
  end

  rescue_from ActiveRecord::RecordNotFound do
    render json: { error: "not_found" }, status: :not_found
  end

  rescue_from ActiveRecord::RecordInvalid do |error|
    render json: { error: "invalid_record", details: error.record.errors.full_messages }, status: :unprocessable_entity
  end

  rescue_from ActionController::ParameterMissing do
    render json: { error: "missing_parameter" }, status: :bad_request
  end

  private
    def authenticate_request
      if bearer_token_request?
        token = PersonalAccessToken.authenticate(request.authorization.delete_prefix("Bearer "))
        unless token
          AuditEvent.record!(actor: nil, project: nil, action: "token:authenticate", outcome: "denied", ip_address: request.remote_ip)
          return render json: { error: "unauthorized" }, status: :unauthorized
        end

        Current.personal_access_token = token
        Current.user = token.user
      else
        Current.session = find_session_by_cookie
        Current.user = Current.session&.user
        unless Current.user
          if cookies.encrypted[:session_id].present?
            AuditEvent.record!(actor: nil, project: nil, action: "session:authenticate", outcome: "denied", ip_address: request.remote_ip)
          end
          render json: { error: "unauthorized" }, status: :unauthorized
        end
      end
    end

    def find_session_by_cookie
      session_id = cookies.encrypted[:session_id]
      record = Session.find_by(id: session_id) if session_id
      record if record&.active? && !record.user.disabled?
    end

    def start_new_session_for(user)
      record = user.sessions.create!(user_agent: request.user_agent, ip_address: request.remote_ip)
      Current.session = record
      Current.user = user
      cookies.encrypted[:session_id] = {
        value: record.id, expires: 12.hours.from_now, httponly: true,
        same_site: :lax, secure: Rails.env.production?
      }
      record
    end

    def terminate_session
      Current.session&.destroy!
      Current.session = nil
      Current.user = nil
      cookies.delete(:session_id)
    end

    def bearer_token_request?
      request.authorization.to_s.start_with?("Bearer ")
    end

    def require_browser_session!
      return true if Current.session

      render json: { error: "browser_session_required" }, status: :forbidden
      false
    end

    def current_project
      @current_project ||= Project.find_by!(public_id: params[:project_id] || params[:id])
    end

    DEFAULT_PER_PAGE = 25
    MAX_PER_PAGE = 100

    # Paginates an already project-scoped relation. The scope must be ordered for
    # stable paging. Returns [records, pagination_meta].
    def paginate(scope)
      page = [ params.fetch(:page, 1).to_i, 1 ].max
      per_page = params.fetch(:per_page, DEFAULT_PER_PAGE).to_i.clamp(1, MAX_PER_PAGE)
      total = scope.count
      records = scope.limit(per_page).offset((page - 1) * per_page)
      [ records, { page: page, per_page: per_page, total: total } ]
    end

    def authorize_project!(scope, project: current_project, resource: nil)
      permitted = Access::Policy.new(Current.user, project).permits_scope?(scope)
      if Current.personal_access_token
        permitted &&= Current.personal_access_token.project_id == project.id
        permitted &&= Current.personal_access_token.permits?(scope)
      end
      AuditEvent.record!(actor: Current.user, project: project, action: scope,
        outcome: permitted ? "allowed" : "denied", resource: resource, ip_address: request.remote_ip)
      return true if permitted

      render json: { error: "not_found" }, status: :not_found
      false
    end

    # Researchers change only plans they created (and their manifests, runs,
    # artifacts, and results); project maintainers and system admins change any.
    # Plans created before ownership was recorded have no creator and are
    # maintainer-only. Call after authorize_project!("experiments:write").
    def authorize_plan_owner!(plan)
      permitted = plan_writable?(plan)
      AuditEvent.record!(actor: Current.user, project: current_project, action: "experiments:own",
        outcome: permitted ? "allowed" : "denied", resource: plan, ip_address: request.remote_ip)
      return true if permitted

      render json: { error: "not_plan_owner" }, status: :forbidden
      false
    end

    def plan_writable?(plan)
      policy = Access::Policy.new(Current.user, current_project)
      return false unless policy.permits_scope?("experiments:write")
      return false if Current.personal_access_token && !Current.personal_access_token.permits?("experiments:write")

      policy.manage_experiments? || (plan.created_by_id.present? && plan.created_by_id == Current.user.id)
    end

    def authorize_member_management!(project: current_project)
      permitted = Current.personal_access_token.nil? && Access::Policy.new(Current.user, project).manage_members?
      AuditEvent.record!(actor: Current.user, project: project, action: "members:manage",
        outcome: permitted ? "allowed" : "denied", ip_address: request.remote_ip)
      return true if permitted

      render json: { error: "not_found" }, status: :not_found
      false
    end
end
