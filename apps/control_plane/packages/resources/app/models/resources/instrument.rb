class Resources::Instrument < Resources::Record
  RESOURCE_ID_FORMAT = %r{\Areg:instrument/[A-Za-z0-9_-]+\z}

  belongs_to :host, class_name: "Resources::Host", inverse_of: :instruments
  has_many :channels, class_name: "Resources::Channel", foreign_key: :instrument_id,
    inverse_of: :instrument, dependent: :restrict_with_error

  # Connection fields each driver needs: how the acquisition host reaches the
  # device. A commissioning fact (meter adapter contract §9), never a manifest setting.
  CONNECTION_FIELDS = %w[i2c_bus address clock_source].freeze
  INA260_ADDRESSES = (0x40..0x4F)
  HOST_CLOCK_SOURCES = %w[host_utc ntp_disciplined].freeze

  validates :resource_id, presence: true, uniqueness: true, format: { with: RESOURCE_ID_FORMAT }
  validates :model, presence: true
  validate :connection_is_valid

  private
    def connection_is_valid
      unless connection.is_a?(Hash)
        errors.add(:connection, "must be an object")
        return
      end
      unknown = connection.keys - CONNECTION_FIELDS
      errors.add(:connection, "has unknown fields: #{unknown.join(', ')}") if unknown.any?
      return unless driver == "ina260"

      bus, address = connection["i2c_bus"], connection["address"]
      errors.add(:connection, "i2c_bus must be a bus number (0-255)") unless bus.is_a?(Integer) && bus.between?(0, 255)
      unless address.is_a?(Integer) && INA260_ADDRESSES.cover?(address)
        errors.add(:connection, "address must be an INA260 I2C address (64-79, i.e. 0x40-0x4F)")
      end
      if connection.key?("clock_source") && !HOST_CLOCK_SOURCES.include?(connection["clock_source"])
        errors.add(:connection, "clock_source must be one of #{HOST_CLOCK_SOURCES.join(', ')}")
      end
    end
end
