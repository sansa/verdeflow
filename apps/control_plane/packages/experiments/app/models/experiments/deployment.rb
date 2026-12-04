# The software under test, deployed on its target machine before a series'
# runs (#65): the manifest's pinned images, started with docker compose by the
# machine's device agent, ready once its readiness probe passes. The agent
# claims a pending deployment on its heartbeat and receives the registry
# logins it needs then; it reports deploying, ready, or failed.
class Experiments::Deployment < Experiments::Record
  STATES = %w[pending deploying ready failed expired].freeze
  ACTIVE = %w[pending deploying].freeze

  belongs_to :manifest, class_name: "Experiments::Manifest"
  belongs_to :series, class_name: "Experiments::Series", optional: true

  validates :machine_identity, presence: true
  validates :state, inclusion: { in: STATES }

  before_validation { self.public_id ||= SecureRandom.uuid }

  scope :pending, -> { where(state: "pending") }
  scope :active, -> { where(state: ACTIVE) }

  def active? = ACTIVE.include?(state)
  def finished? = %w[ready failed expired].include?(state)
end
