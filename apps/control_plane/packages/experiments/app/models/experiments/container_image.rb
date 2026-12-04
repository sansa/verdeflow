# A container image a project runs as the software under test (or a
# dependency), e.g. ghcr.io/sansa/petclinic-rest. A private repository names
# the registry login that can pull it. Manifests pin an image by digest.
class Experiments::ContainerImage < Experiments::Record
  REPOSITORY_FORMAT = %r{\A[a-z0-9.-]+(:\d+)?/[a-z0-9._/-]+\z}

  belongs_to :project
  belongs_to :registry_credential, class_name: "Experiments::RegistryCredential", optional: true, inverse_of: :images

  normalizes :repository, with: ->(v) { v.strip.downcase }

  validates :name, presence: true
  validates :repository, presence: true, uniqueness: { scope: :project_id },
    format: { with: REPOSITORY_FORMAT, message: "must be registry/path, e.g. ghcr.io/owner/app" }
  validate :credential_matches

  before_validation { self.public_id ||= SecureRandom.uuid }

  def registry = repository.split("/", 2).first
  def path = repository.split("/", 2).last

  private
    def credential_matches
      return unless registry_credential

      errors.add(:registry_credential, "belongs to another project") if registry_credential.project_id != project_id
      errors.add(:registry_credential, "is for #{registry_credential.registry}, not #{registry}") if registry_credential.registry != registry
    end
end
