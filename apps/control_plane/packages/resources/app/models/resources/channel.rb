class Resources::Channel < Resources::Record
  RESOURCE_ID_FORMAT = %r{\Areg:channel/[A-Za-z0-9_-]+\z}

  MEASUREMENT_CLASSES = %w[hardware_measured software_estimated simulated imported].freeze
  OBSERVABLES = %w[raw_current_voltage power energy_counter].freeze
  BOUNDARIES = %w[ac_wall dc_rail component_rapl gpu_telemetry process_estimate other].freeze
  CLOCK_SOURCES = %w[device_monotonic host_utc ntp_disciplined].freeze
  QUANTITIES = %w[current voltage power energy].freeze
  UNITS = %w[A V W J Wh mA mV mW].freeze

  STATES = %w[planned commissioning available maintenance quarantined retired].freeze
  TRANSITIONS = {
    "planned" => %w[commissioning retired],
    "commissioning" => %w[available quarantined retired],
    "available" => %w[maintenance quarantined retired],
    "maintenance" => %w[available quarantined retired],
    "quarantined" => %w[maintenance retired]
  }.freeze

  belongs_to :instrument, class_name: "Resources::Instrument", inverse_of: :channels
  has_many :revisions, -> { order(:version) }, class_name: "Resources::ChannelRevision",
    foreign_key: :channel_id, inverse_of: :channel, dependent: :destroy

  validates :resource_id, presence: true, uniqueness: true, format: { with: RESOURCE_ID_FORMAT }
  validates :version, numericality: { only_integer: true, greater_than: 0 }
  validates :state, inclusion: { in: STATES }
  validate :capability_is_valid
  validate :valid_state_transition, if: -> { persisted? && will_save_change_to_state? }

  after_create :snapshot_capability

  # Commissioning lifecycle. A channel may only be referenced for measurement
  # once it reaches "available".
  def transition_to!(next_state)
    with_lock { update!(state: next_state.to_s) }
  end

  def available?
    state == "available"
  end
  alias reservable? available?

  # Replaces the capability descriptor, retaining the previous version so that a
  # run recorded against an earlier version can still be interpreted with the
  # capabilities that were true at measurement time.
  def update_capability!(new_capability)
    with_lock do
      update!(capability: new_capability, version: version + 1)
      snapshot_capability
      AuditEvent.record!(actor: nil, project: nil, action: "channel:recapability",
        outcome: "allowed", resource: self)
    end
  end

  def capability_at(requested_version)
    revisions.find_by(version: requested_version)&.capability
  end

  private
    def snapshot_capability
      revisions.create!(version: version, capability: capability, recorded_at: Time.current)
    end

    def valid_state_transition
      previous = state_in_database
      return if TRANSITIONS.fetch(previous, []).include?(state)

      errors.add(:state, "cannot transition from #{previous} to #{state}")
    end

    def capability_is_valid
      unless capability.is_a?(Hash)
        errors.add(:capability, "must be a JSON object")
        return
      end

      add_inclusion_error(:measurement_class, MEASUREMENT_CLASSES)
      add_inclusion_error(:observable, OBSERVABLES)
      add_inclusion_error(:boundary, BOUNDARIES)
      validate_clock
      validate_channels
      if capability["boundary"] == "other" && capability["boundary_detail"].blank?
        errors.add(:capability, "boundary_detail is required when boundary is other")
      end
      if capability["observable"] == "energy_counter" && !capability["counter"].is_a?(Hash)
        errors.add(:capability, "counter is required when observable is energy_counter")
      end
    end

    def add_inclusion_error(key, allowed)
      errors.add(:capability, "#{key} must be one of #{allowed.join(', ')}") unless allowed.include?(capability[key.to_s])
    end

    def validate_clock
      clock = capability["clock"]
      unless clock.is_a?(Hash) && CLOCK_SOURCES.include?(clock["source"]) && [ true, false ].include?(clock["alignable"])
        errors.add(:capability, "clock must declare a valid source and alignable")
      end
    end

    def validate_channels
      channels = capability["channels"]
      unless channels.is_a?(Array) && channels.any?
        errors.add(:capability, "channels must be a non-empty array")
        return
      end

      channels.each do |channel|
        unless channel.is_a?(Hash) && channel["id"].present? &&
            QUANTITIES.include?(channel["quantity"]) && UNITS.include?(channel["unit"])
          errors.add(:capability, "each channel needs id, a valid quantity and unit")
          break
        end
      end
    end
end
