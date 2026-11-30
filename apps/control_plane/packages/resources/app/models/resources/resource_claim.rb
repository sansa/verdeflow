class Resources::ResourceClaim < Resources::Record
  REF_FORMAT = %r{\Areg:[a-z_]+/[A-Za-z0-9_-]+\z}

  belongs_to :reservation, class_name: "Resources::Reservation", inverse_of: :claims

  scope :active, -> { where(released_at: nil) }

  validates :resource_ref, presence: true, format: { with: REF_FORMAT }

  def active?
    released_at.nil?
  end
end
