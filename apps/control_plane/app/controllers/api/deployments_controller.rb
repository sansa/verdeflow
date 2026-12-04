# A manifest's deployments (#65): deploy its target image on its target
# machine now (a series deploys by itself before its runs), and see how the
# latest ones went.
class Api::DeploymentsController < Api::BaseController
  def self.deployment_json(deployment)
    { id: deployment.public_id, state: deployment.state, machine_identity: deployment.machine_identity,
      series_id: deployment.series&.public_id, error: deployment.error, report: deployment.report,
      images: deployment.spec.dig("compose", "services")&.to_h { |name, s| [ name, s["image"] ] },
      created_at: deployment.created_at, claimed_at: deployment.claimed_at, finished_at: deployment.finished_at }
  end

  def index
    return unless authorize_project!("experiments:read")

    deployments = manifest.then { |m| Experiments::Deployment.where(manifest: m).order(created_at: :desc).limit(10) }
    render json: { deployments: deployments.map { |d| self.class.deployment_json(d) } }
  end

  def create
    return unless authorize_project!("experiments:write")
    return render json: { error: "manifest_not_accepted" }, status: :unprocessable_entity unless manifest.state == "accepted"
    return render json: { error: "nothing_to_deploy" }, status: :unprocessable_entity unless DeploymentRunner.deployable?(manifest)

    deployment = DeploymentRunner.start!(manifest, requested_by: Current.user)
    AuditEvent.record!(actor: Current.user, project: current_project, action: "deployment:create", outcome: "allowed",
      resource: deployment, ip_address: request.remote_ip)
    render json: { deployment: self.class.deployment_json(deployment) }, status: :created
  rescue DeploymentRunner::Error, ArgumentError, RegistryClient::Error => e
    render json: { error: "cannot_deploy", detail: e.message }, status: :unprocessable_entity
  end

  private
    def manifest
      # Nested under manifests (param :manifest_id), Rails names the parent manifest_manifest_id.
      @manifest ||= Experiments::Manifest.joins(:plan).where(experiments_plans: { project_id: current_project.id })
        .find(params[:manifest_manifest_id])
    end
end
