# Pins a manifest's target images (#65): when the target (or a dependency)
# names a repository and tag but no digest, the tag is resolved to its digest
# with the project's registry login for that repository (anonymously when the
# project has none), so an accepted manifest always runs the same bytes.
module TargetPinning
  class Error < StandardError; end

  def self.pin(content, project:, client: RegistryClient.new)
    target = content.is_a?(Hash) ? content["target"] : nil
    return content unless target.is_a?(Hash) && target["repository"].present?

    pinned = pin_image(target, project, client)
    pinned["dependencies"] = Array(target["dependencies"]).map { |dep| dep.is_a?(Hash) ? pin_image(dep, project, client) : dep } if target.key?("dependencies")
    content.merge("target" => pinned)
  end

  # The project's login for a repository, if it has the image registered.
  def self.credential_for(project, repository)
    Experiments::ContainerImage.find_by(project: project, repository: repository.to_s.downcase)&.registry_credential
  end

  def self.pin_image(block, project, client)
    return block if block["image_ref"].present? || block["repository"].blank?

    ref = RegistryClient::Reference.parse("#{block['repository']}:#{block['tag'].presence || 'latest'}")
    credential = credential_for(project, ref.repository)
    digest = client.digest(ref, credential)
    credential&.update_column(:last_used_at, Time.current)
    block.merge("repository" => ref.repository, "tag" => ref.tag, "image_ref" => digest)
  rescue RegistryClient::Error, ArgumentError => e
    raise Error, "#{block['repository']}:#{block['tag'] || 'latest'}: #{e.message}"
  end
  private_class_method :pin_image
end
