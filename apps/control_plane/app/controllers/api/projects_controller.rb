class Api::ProjectsController < Api::BaseController
  def index
    projects = Current.personal_access_token ? Project.where(id: Current.personal_access_token.project_id) : Project.visible_to(Current.user)
    render json: { projects: projects.order(:id).map { |project| project_json(project) } }
  end

  def show
    return unless authorize_project!("experiments:read")

    render json: { project: project_json(current_project) }
  end

  private
    def project_json(project)
      { id: project.public_id, name: project.name }
    end
end
