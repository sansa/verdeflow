class Resources::Host < Resources::Record
  ROLES = %w[target load_generator collector control other].freeze
  RESOURCE_ID_FORMAT = %r{\Areg:host/[A-Za-z0-9_-]+\z}

  has_many :instruments, class_name: "Resources::Instrument", foreign_key: :host_id,
    inverse_of: :host, dependent: :restrict_with_error
  has_many :tokens, class_name: "Resources::HostToken", foreign_key: :host_id,
    inverse_of: :host, dependent: :destroy
  has_many :agent_assignments, class_name: "Resources::AgentAssignment", foreign_key: :host_id,
    dependent: :destroy

  # A device agent heartbeats every HEARTBEAT_INTERVAL_S; it counts as online
  # while its last heartbeat is newer than ONLINE_WITHIN.
  HEARTBEAT_INTERVAL_S = 10
  ONLINE_WITHIN = 35.seconds

  # Participant roles on this host go to its device agent (rather than local
  # vf-agent processes) once it has an active device token.
  def device_agent? = tokens.active.exists?

  def agent_online?(at: Time.current) = agent_last_seen_at.present? && agent_last_seen_at > at - ONLINE_WITHIN

  # The agent should report its inventory: it never has, or a refresh was
  # requested after the last report.
  def inventory_refresh_due?
    inventory_at.nil? || (inventory_requested_at.present? && inventory_requested_at > inventory_at)
  end

  # Measurement sources the agent detected on this host (pi5_pmic, powerjoular,
  # codecarbon, rapl, utilization_tdp), each {kind, available, detail}.
  def detected_sources = Array(inventory["sources"]).select { |s| s.is_a?(Hash) && s["kind"].present? }

  validates :resource_id, presence: true, uniqueness: true, format: { with: RESOURCE_ID_FORMAT }
  validates :role, inclusion: { in: ROLES }
  validate :capabilities_is_object
  validate :agent_info_is_object

  private
    def agent_info_is_object
      errors.add(:agent_info, "must be a JSON object") unless agent_info.is_a?(Hash)
      errors.add(:inventory, "must be a JSON object") unless inventory.is_a?(Hash)
    end

    def capabilities_is_object
      errors.add(:capabilities, "must be a JSON object") unless capabilities.is_a?(Hash)
    end
end
