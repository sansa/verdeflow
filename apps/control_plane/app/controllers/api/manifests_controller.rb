class Api::ManifestsController < Api::BaseController
  def show
    return unless authorize_project!("experiments:read")

    manifest = project_manifests.find(params[:manifest_id])
    render json: { manifest: manifest.slice(:id, :revision, :schema_version, :canonicalization, :content, :content_sha256, :state, :accepted_at) }
  end

  def update
    return unless authorize_project!("experiments:write")

    manifest = project_manifests.find(params[:manifest_id])
    manifest.update!(params.permit(:schema_version, content: {}).to_h)
    AuditEvent.record!(actor: Current.user, project: current_project, action: "manifest:update", outcome: "allowed", resource: manifest, ip_address: request.remote_ip)
    render json: { manifest: manifest.slice(:id, :content_sha256, :state) }
  end

  private
    def project_manifests
      Experiments::Manifest.joins(:plan).where(experiments_plans: { project_id: current_project.id })
    end
end
