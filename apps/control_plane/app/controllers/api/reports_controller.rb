# VerdeFlow-branded PDF reports (Reports::ManifestReport, Reports::PlanReport):
#
#   GET /api/projects/:pid/manifests/:manifest_id/report   one manifest
#   GET /api/projects/:pid/plans/:plan_id/report           a plan and its manifests
class Api::ReportsController < Api::BaseController
  def manifest
    return unless authorize_project!("experiments:read")

    manifest = Experiments::Manifest.joins(:plan).where(experiments_plans: { project_id: current_project.id })
      .find(params[:manifest_manifest_id])
    send_report(Reports::ManifestReport.new(manifest), manifest)
  end

  def plan
    return unless authorize_project!("experiments:read")

    plan = Experiments::Plan.where(project: current_project).find_by!(public_id: params[:plan_plan_id])
    send_report(Reports::PlanReport.new(plan), plan)
  end

  private
    def send_report(report, resource)
      pdf = report.render
      AuditEvent.record!(actor: Current.user, project: current_project, action: "report:download", outcome: "allowed",
        resource: resource, ip_address: request.remote_ip)
      send_data pdf, filename: report.filename, type: "application/pdf", disposition: "attachment"
    end
end
