class Api::ManifestsController < Api::BaseController
  SUPPORTED_SCHEMA_VERSIONS = %w[0.1.0].freeze

  def index
    return unless authorize_project!("experiments:read")

    scope = project_manifests
    scope = scope.where(experiments_plans: { public_id: params[:plan_id] }) if params[:plan_id].present?
    manifests, pagination = paginate(scope.order(:id))
    render json: { manifests: manifests.map { |manifest| manifest_json(manifest) }, pagination: pagination }
  end

  def show
    return unless authorize_project!("experiments:read")

    manifest = project_manifests.find(params[:manifest_id])
    render json: { manifest: manifest_json(manifest, content: true) }
  end

  def create
    return unless authorize_project!("experiments:write")

    schema_version = params.require(:schema_version)
    unless SUPPORTED_SCHEMA_VERSIONS.include?(schema_version)
      return render json: { error: "unsupported_schema_version", supported: SUPPORTED_SCHEMA_VERSIONS },
        status: :unprocessable_entity
    end

    plan = project_plans.find_by!(public_id: params.require(:plan_id))
    return unless authorize_plan_owner!(plan)
    content = pin_target(params.require(:content).permit!.to_h) or return
    return if refuse_invalid(content, plan_public_id: plan.public_id)
    digest = Digest::SHA256.hexdigest(JSON.generate(content, rfc8785: true))

    created = false
    manifest = plan.with_lock do
      plan.manifests.find_by(content_sha256: digest, state: "draft") || begin
        created = true
        plan.manifests.create!(revision: plan.manifests.maximum(:revision).to_i + 1,
          schema_version: schema_version, content: content)
      end
    end

    if created
      AuditEvent.record!(actor: Current.user, project: current_project, action: "manifest:create",
        outcome: "allowed", resource: manifest, ip_address: request.remote_ip)
    end
    render json: { manifest: manifest_json(manifest) }, status: created ? :created : :ok
  rescue JSON::GeneratorError
    render json: { error: "invalid_record", details: [ "content must be canonicalizable JSON" ] },
      status: :unprocessable_entity
  end

  def accept
    return unless authorize_project!("experiments:write")

    manifest = project_manifests.find(params[:manifest_id])
    return unless authorize_plan_owner!(manifest.plan)
    return render json: { manifest: manifest_json(manifest) }, status: :ok if manifest.state == "accepted"
    # A draft stored before validation existed (or under an older contract) is
    # checked again: nothing invalid is ever accepted.
    return if refuse_invalid(manifest.content, plan_public_id: manifest.plan.public_id, revision: manifest.revision)

    manifest.accept!
    AuditEvent.record!(actor: Current.user, project: current_project, action: "manifest:accept",
      outcome: "allowed", resource: manifest, ip_address: request.remote_ip)
    render json: { manifest: manifest_json(manifest) }
  end

  # Downloads the manifest's raw data as a ZIP: the manifest, a runs.csv
  # summary, and per run its result documents and retained samples.
  def export
    return unless authorize_project!("experiments:read")
    return unless authorize_project!("artifacts:read")

    manifest = project_manifests.find(params[:manifest_id])
    export = ManifestExport.new(manifest)
    data = export.build
    AuditEvent.record!(actor: Current.user, project: current_project, action: "manifest:export",
      outcome: "allowed", resource: manifest, ip_address: request.remote_ip)
    send_data data, filename: export.filename, type: "application/zip", disposition: "attachment"
  end

  def update
    return unless authorize_project!("experiments:write")

    manifest = project_manifests.find(params[:manifest_id])
    return unless authorize_plan_owner!(manifest.plan)
    attributes = params.permit(:schema_version).to_h
    if params.key?(:content)
      attributes["content"] = pin_target(params.require(:content).permit!.to_h) or return
    end
    if attributes.key?("content")
      return if refuse_invalid(attributes["content"], plan_public_id: manifest.plan.public_id, revision: manifest.revision)
    end
    manifest.update!(attributes)
    AuditEvent.record!(actor: Current.user, project: current_project, action: "manifest:update",
      outcome: "allowed", resource: manifest, ip_address: request.remote_ip)
    render json: { manifest: manifest_json(manifest) }
  end

  # Discards a draft manifest. Only drafts: an accepted manifest is immutable and
  # is the reference for its runs (a draft can have no runs). Audited.
  def destroy
    return unless authorize_project!("experiments:write")

    manifest = project_manifests.find(params[:manifest_id])
    return unless authorize_plan_owner!(manifest.plan)
    unless manifest.state == "draft"
      return render json: { error: "manifest_not_draft", detail: "accepted manifests are immutable" },
        status: :unprocessable_entity
    end

    manifest.destroy!
    AuditEvent.record!(actor: Current.user, project: current_project, action: "manifest:discard",
      outcome: "allowed", resource: manifest, ip_address: request.remote_ip)
    render json: { discarded: true, manifest: { id: manifest.id, revision: manifest.revision } }
  end

  private
    # A target image named by tag is pinned to its digest first (#65); returns
    # the pinned content, or nil after refusing an image that cannot be resolved.
    def pin_target(content)
      TargetPinning.pin(content, project: current_project)
    rescue TargetPinning::Error => e
      render json: { error: "image_not_resolved", details: [ e.message ] }, status: :unprocessable_entity
      nil
    end

    # Renders 422 invalid_manifest with [{path, message}] when the document fails
    # the schema contract (ManifestValidator); returns true if it refused.
    def refuse_invalid(content, plan_public_id:, revision: nil)
      errors = ManifestValidator.validate(content, plan_public_id: plan_public_id, revision: revision)
      return false if errors.empty?

      render json: { error: "invalid_manifest", errors: errors }, status: :unprocessable_entity
      true
    end

    def project_plans
      Experiments::Plan.where(project_id: current_project.id)
    end

    def project_manifests
      Experiments::Manifest.joins(:plan).where(experiments_plans: { project_id: current_project.id })
    end

    def manifest_json(manifest, content: false)
      json = { id: manifest.id, plan_id: manifest.plan.public_id, revision: manifest.revision,
        schema_version: manifest.schema_version, canonicalization: manifest.canonicalization,
        content_sha256: manifest.content_sha256, state: manifest.state, accepted_at: manifest.accepted_at }
      json[:content] = manifest.content if content
      json
    end
end
