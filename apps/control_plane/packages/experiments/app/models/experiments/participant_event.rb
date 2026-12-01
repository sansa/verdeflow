# One accepted participant report for an attempt (cross-host coordination). The
# measured window and each host's clock relation are derived from these rows by
# Coordination; they are never edited.
class Experiments::ParticipantEvent < Experiments::Record
  ROLES = %w[target collector load_generator control].freeze

  belongs_to :attempt, class_name: "Experiments::Attempt"

  validates :role, inclusion: { in: ROLES }
  validates :machine_identity, :operation, :received_at, presence: true
  validates :command_id, uniqueness: { scope: [ :attempt_id, :role ] }, allow_nil: true
  validates :rtt_s, numericality: { greater_than_or_equal_to: 0 }, allow_nil: true

  def readonly?
    persisted?
  end
end
