# The container images a project runs (#65): the software under test and its
# dependencies. Members with write access add and edit them; a private image
# names the registry login that can pull it. `tags` lists the image's tags and
# `resolve` turns a tag into its digest, which manifests pin.
class Api::ContainerImagesController < Api::BaseController
  def self.image_json(image)
    { id: image.public_id, name: image.name, repository: image.repository, description: image.description,
      registry_credential_id: image.registry_credential&.public_id, registry_credential: image.registry_credential&.name,
      created_at: image.created_at }
  end

  def index
    return unless authorize_project!("experiments:read")

    images = Experiments::ContainerImage.where(project: current_project).includes(:registry_credential).order(:name)
    render json: { images: images.map { |i| self.class.image_json(i) } }
  end

  def create
    return unless authorize_project!("experiments:write")

    image = Experiments::ContainerImage.create!(project: current_project, created_by_id: Current.user.id, **image_params)
    render json: { image: self.class.image_json(image) }, status: :created
  rescue ActiveRecord::RecordInvalid => e
    render json: { error: "invalid_image", details: e.record.errors.full_messages }, status: :unprocessable_entity
  end

  def update
    return unless authorize_project!("experiments:write")

    image = find_image
    image.update!(image_params)
    render json: { image: self.class.image_json(image) }
  rescue ActiveRecord::RecordInvalid => e
    render json: { error: "invalid_image", details: e.record.errors.full_messages }, status: :unprocessable_entity
  end

  def destroy
    return unless authorize_project!("experiments:write")

    find_image.destroy!
    head :no_content
  end

  def tags
    return unless authorize_project!("experiments:read")

    image = find_image
    render json: { tags: registry.tags(RegistryClient::Reference.parse(image.repository), image.registry_credential) }
  rescue RegistryClient::Error => e
    render json: { error: "registry_error", detail: e.message }, status: :bad_gateway
  end

  def resolve
    return unless authorize_project!("experiments:read")

    image = find_image
    ref = RegistryClient::Reference.parse("#{image.repository}:#{params.require(:tag)}")
    digest = registry.digest(ref, image.registry_credential)
    image.registry_credential&.update_column(:last_used_at, Time.current)
    render json: { repository: image.repository, tag: ref.tag, digest: digest, reference: ref.pinned(digest) }
  rescue RegistryClient::Error => e
    render json: { error: "registry_error", detail: e.message }, status: :bad_gateway
  end

  private
    def find_image
      Experiments::ContainerImage.where(project: current_project).find_by!(public_id: params[:image_id])
    end

    def image_params
      attrs = params.permit(:name, :repository, :description).to_h.symbolize_keys
      if params.key?(:registry_credential_id)
        attrs[:registry_credential] = params[:registry_credential_id].presence &&
          Experiments::RegistryCredential.where(project: current_project).find_by!(public_id: params[:registry_credential_id])
      end
      attrs
    end

    def registry = RegistryClient.new
end
