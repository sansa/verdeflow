class Resources::Host < Resources::Record
  ROLES = %w[target load_generator collector control other].freeze
  RESOURCE_ID_FORMAT = %r{\Areg:host/[A-Za-z0-9_-]+\z}

  has_many :instruments, class_name: "Resources::Instrument", foreign_key: :host_id,
    inverse_of: :host, dependent: :restrict_with_error

  validates :resource_id, presence: true, uniqueness: true, format: { with: RESOURCE_ID_FORMAT }
  validates :role, inclusion: { in: ROLES }
  validate :capabilities_is_object

  private
    def capabilities_is_object
      errors.add(:capabilities, "must be a JSON object") unless capabilities.is_a?(Hash)
    end
end
