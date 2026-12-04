# A project's login to a container registry (e.g. ghcr.io with a GitHub token
# that can read packages). The token is encrypted with Active Record
# encryption (keys in the environment's Rails credentials), never serialized,
# and only handed to a device agent at the moment it deploys an image.
class Experiments::RegistryCredential < Experiments::Record
  HOST_FORMAT = /\A[a-z0-9.-]+(:\d+)?\z/

  belongs_to :project
  has_many :images, class_name: "Experiments::ContainerImage", inverse_of: :registry_credential,
    dependent: :nullify

  encrypts :token

  normalizes :registry, with: ->(v) { v.strip.downcase.delete_prefix("https://").delete_suffix("/") }
  normalizes :username, :name, with: ->(v) { v.strip }

  validates :name, presence: true, uniqueness: { scope: :project_id }
  validates :registry, presence: true, format: { with: HOST_FORMAT, message: "must be a registry host, e.g. ghcr.io" }
  validates :username, presence: true
  validates :token, presence: true

  before_validation { self.public_id ||= SecureRandom.uuid }

  # The token, or nil if it cannot be decrypted (the encryption keys changed);
  # it then has to be entered again.
  def readable_token
    token
  rescue ActiveRecord::Encryption::Errors::Decryption
    nil
  end
end
