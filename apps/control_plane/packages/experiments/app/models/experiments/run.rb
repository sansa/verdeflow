class Experiments::Run < Experiments::Record
  STATES = %w[pending active finished failed cancelled].freeze
  TRANSITIONS = {
    "pending" => %w[active cancelled],
    "active" => %w[finished failed cancelled]
  }.freeze

  belongs_to :manifest, class_name: "Experiments::Manifest", inverse_of: :runs
  has_many :attempts, class_name: "Experiments::Attempt", foreign_key: :run_id, inverse_of: :run, dependent: :restrict_with_error
  has_many :artifacts, class_name: "Experiments::Artifact", foreign_key: :run_id, inverse_of: :run, dependent: :restrict_with_error
  has_many :results, class_name: "Experiments::Result", foreign_key: :run_id, inverse_of: :run, dependent: :restrict_with_error
  # A run started by a series (#26), its place in it, whether it was loaded or an
  # idle baseline, and for a loaded run the baseline it is compared with.
  belongs_to :series, class_name: "Experiments::Series", optional: true, inverse_of: :runs
  belongs_to :baseline_run, class_name: "Experiments::Run", optional: true
  # prime: a series' warm-up run before the first measured run; recorded, but
  # excluded from every statistic and comparison.
  CONDITIONS = %w[load baseline prime].freeze

  validates :repetition_index, numericality: { only_integer: true, greater_than: 0 }, uniqueness: { scope: :manifest_id }
  validates :state, inclusion: { in: STATES }
  validates :condition, inclusion: { in: CONDITIONS }
  validate :manifest_is_accepted, on: :create
  validate :valid_state_transition, if: -> { persisted? && will_save_change_to_state? }
  validate :successful_attempt_required_for_finish, if: -> { state == "finished" && will_save_change_to_state? }

  def transition_to!(next_state)
    with_lock { update!(state: next_state.to_s) }
  end

  def start_attempt!
    with_lock do
      latest = attempts.order(sequence: :desc).first
      unless %w[pending active].include?(state) && (latest.nil? || latest.state == "failed")
        errors.add(:base, "run cannot start another attempt")
        raise ActiveRecord::RecordInvalid, self
      end

      update!(state: "active") if state == "pending"
      attempts.create!(sequence: latest ? latest.sequence + 1 : 1)
    end
  end

  private
    def manifest_is_accepted
      errors.add(:manifest, "must be accepted") unless manifest&.state == "accepted"
    end

    def valid_state_transition
      previous = state_in_database
      return if TRANSITIONS.fetch(previous, []).include?(state)

      errors.add(:state, "cannot transition from #{previous} to #{state}")
    end

    def successful_attempt_required_for_finish
      errors.add(:state, "requires a successful attempt") unless attempts.order(sequence: :desc).first&.state == "succeeded"
    end
end
