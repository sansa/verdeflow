class Resources::Lease < Resources::Record
  STATES = %w[active expired released].freeze

  belongs_to :reservation, class_name: "Resources::Reservation", inverse_of: :leases
  has_many :grants, class_name: "Resources::AttemptGrant", foreign_key: :lease_id,
    inverse_of: :lease, dependent: :destroy

  validates :fencing_token, numericality: { only_integer: true, greater_than: 0 }
  validates :state, inclusion: { in: STATES }
  validates :expires_at, presence: true

  def expired?(at: Time.current)
    expires_at < at
  end

  # Fenced when superseded by a higher fencing token, expired, or no longer
  # active. State mutations presenting this lease are rejected once it is fenced.
  def fenced?(at: Time.current)
    return true unless state == "active"
    return true if expired?(at: at)

    fencing_token < reservation.leases.maximum(:fencing_token)
  end

  def renew!(ttl:)
    with_lock do
      raise Superseded, "lease #{id} is #{state}" unless state == "active"

      update!(expires_at: Time.current + ttl, heartbeat_at: Time.current)
    end
  end

  def issue_grant!(machine_identity:, role:, attempt_ref:, resource_refs:, operations:, ttl:)
    Resources::AttemptGrant.issue!(lease: self, machine_identity: machine_identity, role: role,
      attempt_ref: attempt_ref, resource_refs: resource_refs, operations: operations, ttl: ttl)
  end

  class Superseded < StandardError; end
end
