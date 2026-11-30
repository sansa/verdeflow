class Experiments::Attempt < Experiments::Record
  STATES = %w[pending running succeeded failed cancelled].freeze
  TRANSITIONS = {
    "pending" => %w[running failed cancelled],
    "running" => %w[succeeded failed cancelled]
  }.freeze
  TERMINAL_STATES = %w[succeeded failed cancelled].freeze

  belongs_to :run, class_name: "Experiments::Run", inverse_of: :attempts

  validates :sequence, numericality: { only_integer: true, greater_than: 0 }, uniqueness: { scope: :run_id }
  validates :state, inclusion: { in: STATES }
  validate :valid_state_transition, if: -> { persisted? && will_save_change_to_state? }
  validate :timestamps_match_state

  def transition_to!(next_state)
    next_state = next_state.to_s
    with_lock do
      attributes = { state: next_state }
      attributes[:started_at] = Time.current if next_state == "running" && started_at.nil?
      attributes[:finished_at] = Time.current if TERMINAL_STATES.include?(next_state) && finished_at.nil?
      update!(attributes)
    end
  end

  private
    def valid_state_transition
      previous = state_in_database
      return if TRANSITIONS.fetch(previous, []).include?(state)

      errors.add(:state, "cannot transition from #{previous} to #{state}")
    end

    def timestamps_match_state
      errors.add(:started_at, "is required when running") if state == "running" && started_at.nil?
      errors.add(:finished_at, "is required when terminal") if TERMINAL_STATES.include?(state) && finished_at.nil?
      errors.add(:finished_at, "must follow start") if started_at && finished_at && finished_at < started_at
    end
end
