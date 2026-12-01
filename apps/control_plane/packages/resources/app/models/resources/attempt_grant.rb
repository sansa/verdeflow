class Resources::AttemptGrant < Resources::Record
  SECRET_PREFIX = "vfgrant_"
  ROLES = %w[target load_generator collector control].freeze

  # Authorization failures. Each is raised without mutating any state.
  class Error < StandardError; end
  class Unknown < Error; end
  class Revoked < Error; end
  class Expired < Error; end
  class WrongMachine < Error; end
  class NotPermitted < Error; end
  class Fenced < Error; end

  belongs_to :lease, class_name: "Resources::Lease", inverse_of: :grants

  validates :machine_identity, :attempt_ref, presence: true
  validates :role, inclusion: { in: ROLES }
  validates :token_digest, presence: true, uniqueness: true
  validates :expires_at, presence: true

  # Issues an opaque grant and returns [grant, raw_secret]. Only the digest is
  # stored; the secret is shown once.
  def self.issue!(lease:, machine_identity:, role:, attempt_ref:, resource_refs:, operations:, ttl:)
    raw = SECRET_PREFIX + SecureRandom.urlsafe_base64(32)
    grant = create!(lease: lease, machine_identity: machine_identity, role: role, attempt_ref: attempt_ref,
      resource_refs: Array(resource_refs), operations: Array(operations).map(&:to_s),
      token_digest: Digest::SHA256.hexdigest(raw), expires_at: Time.current + ttl, state: "active")
    [ grant, raw ]
  end

  # Authorizes a participant operation, enforcing identity, revocation, expiry,
  # permitted operation and resource, and lease fencing. Raises a specific error
  # on any failure and never changes state.
  def self.authorize!(secret:, machine_identity:, operation:, resource_ref: nil, at: Time.current)
    grant = find_by(token_digest: Digest::SHA256.hexdigest(secret.to_s))
    raise Unknown, "unknown grant" if grant.nil?

    grant.send(:enforce!, machine_identity: machine_identity, operation: operation, resource_ref: resource_ref, at: at)
    grant.update_column(:last_seen_at, at) # authorized contact: a heartbeat for agent presence
    grant
  end

  def revoke!
    update!(state: "revoked")
  end

  private
    def enforce!(machine_identity:, operation:, resource_ref:, at:)
      raise Revoked, "grant is revoked" unless state == "active"
      raise Expired, "grant has expired" if expires_at < at
      raise WrongMachine, "machine identity mismatch" unless self.machine_identity == machine_identity
      raise NotPermitted, "operation #{operation} is not permitted" unless operations.include?(operation.to_s)
      if resource_ref && !resource_refs.include?(resource_ref)
        raise NotPermitted, "resource #{resource_ref} is not permitted"
      end
      raise Fenced, "lease is fenced" if lease.fenced?(at: at)
    end
end
