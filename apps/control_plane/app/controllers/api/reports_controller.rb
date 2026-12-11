# VerdeFlow-branded PDF reports (Reports::ManifestReport, Reports::PlanReport):
#
#   GET /api/projects/:pid/manifests/:manifest_id/report   one manifest
#   GET /api/projects/:pid/plans/:plan_id/report           a plan and its manifests
class Api::ReportsController < Api::BaseController
  def manifest
    return unless authorize_project!("experiments:read")

    manifest = Experiments::Manifest.joins(:plan).where(experiments_plans: { project_id: current_project.id })
      .find(params[:manifest_manifest_id])
    send_report(Reports::ManifestReport.new(manifest, filter: run_filter), manifest)
  end

  def plan
    return unless authorize_project!("experiments:read")

    plan = Experiments::Plan.where(project: current_project).find_by!(public_id: params[:plan_plan_id])
    send_report(Reports::PlanReport.new(plan, filter: run_filter), plan)
  end

  private
    # The runs table's filters (RunsQuery::FILTERS), so a report covers the runs the page shows.
    def run_filter
      params.permit(*RunsQuery::FILTERS).to_h.symbolize_keys
    end

    def send_report(report, resource)
      pdf = report.render
      AuditEvent.record!(actor: Current.user, project: current_project, action: "report:download", outcome: "allowed",
        resource: resource, ip_address: request.remote_ip)
      send_data pdf, filename: report.filename, type: "application/pdf", disposition: "attachment"
    end
end
