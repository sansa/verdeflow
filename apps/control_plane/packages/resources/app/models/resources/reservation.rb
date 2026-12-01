class Resources::Reservation < Resources::Record
  # A required resource is not available for measurement (unknown, uncommissioned,
  # or offline). Distinct from a contention Conflict.
  class ResourceUnavailable < StandardError
    attr_reader :resource_ref

    def initialize(resource_ref, detail = nil)
      @resource_ref = resource_ref
      super("resource #{resource_ref} is not available#{": #{detail}" if detail}")
    end
  end

  # Another active reservation already holds a required resource.
  class Conflict < StandardError
    attr_reader :resource_ref

    def initialize(resource_ref)
      @resource_ref = resource_ref
      super("resource #{resource_ref} is already reserved")
    end
  end

  STATES = %w[active released quarantined].freeze
  CHANNEL_REF = %r{\Areg:channel/}
  HOST_REF = %r{\Areg:host/}

  belongs_to :project, optional: true
  has_many :claims, class_name: "Resources::ResourceClaim", foreign_key: :reservation_id,
    inverse_of: :reservation, dependent: :destroy
  has_many :leases, class_name: "Resources::Lease", foreign_key: :reservation_id,
    inverse_of: :reservation, dependent: :destroy

  validates :state, inclusion: { in: STATES }

  # Acquires a fresh lease with a monotonically higher fencing token, superseding
  # any prior active lease so an earlier holder is fenced out.
  def acquire_lease!(ttl:)
    with_lock do
      leases.where(state: "active").update_all(state: "expired")
      leases.create!(fencing_token: leases.maximum(:fencing_token).to_i + 1,
        expires_at: Time.current + ttl, state: "active")
    end
  end

  def current_lease
    leases.where(state: "active").order(fencing_token: :desc).first
  end

  # Cleanup is uncertain (an expired lease, a collector that went silent mid
  # acquisition): the reserved channels are quarantined, so nothing can reserve
  # them until a lab operator checks them (Devices: quarantined -> maintenance
  # -> available). The reservation is kept as quarantined for the record, and its
  # claims are released so they never block the channel past that recovery.
  # Returns the channel refs quarantined.
  def quarantine!
    with_lock do
      refs = claims.where(released_at: nil).pluck(:resource_ref)
      claims.where(released_at: nil).update_all(released_at: Time.current)
      update!(state: "quarantined")
      refs.filter_map do |ref|
        channel = Resources::Channel.find_by(resource_id: ref)
        next unless channel && Resources::Channel::TRANSITIONS.fetch(channel.state, []).include?("quarantined")

        channel.transition_to!(:quarantined)
        ref
      end
    end
  end

  # Atomically reserves every resource in resource_refs, or nothing. If any
  # resource is unavailable or already held, the whole reservation rolls back and
  # a specific error naming the resource is raised, leaving no partial claims.
  def self.reserve!(resource_refs:, held_by: nil, project: nil)
    refs = resource_refs.uniq
    transaction do
      refs.each { |ref| ensure_available!(ref) }
      reservation = create!(held_by: held_by, project: project, state: "active")
      refs.each do |ref|
        begin
          reservation.claims.create!(resource_ref: ref)
        rescue ActiveRecord::RecordNotUnique
          raise Conflict, ref
        end
      end
      reservation
    end
  end

  # Frees the reserved resources. Its lease stays as it is, so agents that retry
  # a final report still get an idempotent answer; when that lease later
  # expires, the lease reconciler closes it as released (never quarantine).
  def release!
    with_lock do
      return self if state == "released"

      claims.where(released_at: nil).update_all(released_at: Time.current)
      update!(state: "released")
    end
    self
  end

  def self.ensure_available!(ref)
    case ref
    when CHANNEL_REF
      Resources::Registry.resolve_channel!(ref)
    when HOST_REF
      host = Resources::Host.find_by(resource_id: ref)
      raise ResourceUnavailable.new(ref, "unknown host") if host.nil?
      raise ResourceUnavailable.new(ref, "state #{host.state}") unless host.state == "available"
    end
    # Other kinds (instruments, outlets) have no availability model yet and are
    # accepted as references; the active-claim uniqueness still prevents overlap.
  rescue Resources::Registry::Uncommissioned => error
    raise ResourceUnavailable.new(ref, error.message)
  end
  private_class_method :ensure_available!
end
