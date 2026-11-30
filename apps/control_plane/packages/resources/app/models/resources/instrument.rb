class Resources::Instrument < Resources::Record
  RESOURCE_ID_FORMAT = %r{\Areg:instrument/[A-Za-z0-9_-]+\z}

  belongs_to :host, class_name: "Resources::Host", inverse_of: :instruments
  has_many :channels, class_name: "Resources::Channel", foreign_key: :instrument_id,
    inverse_of: :instrument, dependent: :restrict_with_error

  validates :resource_id, presence: true, uniqueness: true, format: { with: RESOURCE_ID_FORMAT }
  validates :model, presence: true
end
