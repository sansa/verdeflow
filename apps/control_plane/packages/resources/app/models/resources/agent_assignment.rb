# A participant role (target, collector, load generator) of an attempt that a
# device agent runs. Created at run start for a host with an active device
# token; the agent claims it on its next heartbeat, and only then is the
# attempt grant issued and handed over, so no grant secret is ever stored.
class Resources::AgentAssignment < Resources::Record
  STATES = %w[pending claimed expired].freeze
  ROLES = %w[target collector load_generator].freeze

  belongs_to :host, class_name: "Resources::Host"
  belongs_to :lease, class_name: "Resources::Lease"

  validates :attempt_ref, presence: true
  validates :role, inclusion: { in: ROLES }
  validates :state, inclusion: { in: STATES }

  scope :pending, -> { where(state: "pending") }
end
