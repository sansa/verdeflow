# A series runs a manifest's repetitions in a fixed, recorded order (#26). With
# an idle baseline each repetition is a pair: a loaded run and a baseline run
# (the target running, no load), compared by power so net energy per request
# can be reported. Pair order alternates, or is shuffled reproducibly from
# `ordering.seed` when `ordering.randomize` is set, so slow drift in the host's
# background load does not bias one condition.
class Experiments::Series < Experiments::Record
  self.table_name = "experiments_series"

  STATES = %w[pending running finished failed cancelled].freeze
  ACTIVE = %w[pending running].freeze

  belongs_to :manifest, class_name: "Experiments::Manifest"
  has_many :runs, -> { order(:series_position) }, class_name: "Experiments::Run", foreign_key: :series_id,
    inverse_of: :series, dependent: :restrict_with_error

  validates :state, inclusion: { in: STATES }
  validates :repetitions, numericality: { only_integer: true, greater_than: 0, less_than_or_equal_to: 50 }

  # The execution order: [{position, condition, repetition}].
  def self.plan_for(repetitions:, baseline:, randomize: false, seed: nil)
    rng = Random.new(seed || 0)
    position = 0
    (1..repetitions).flat_map do |repetition|
      conditions = baseline ? %w[baseline load] : %w[load]
      # Alternate the pair order by default; shuffle it reproducibly on request.
      conditions = conditions.reverse if baseline && (randomize ? rng.rand(2) == 1 : repetition.even?)
      conditions.map { |condition| { "position" => (position += 1), "condition" => condition, "repetition" => repetition } }
    end
  end

  def self.for_manifest!(manifest, created_by_id:, repetitions: nil)
    content = manifest.content || {}
    baseline = content.dig("method", "baseline") == "idle"
    count = (repetitions || content["repetitions"] || 1).to_i
    ordering = content["ordering"] || {}
    create!(manifest: manifest, repetitions: count, baseline: baseline, created_by_id: created_by_id,
      plan: plan_for(repetitions: count, baseline: baseline, randomize: ordering["randomize"] == true, seed: ordering["seed"]))
  end

  def total = plan.size
  def active? = ACTIVE.include?(state)
  def next_step = plan[position]
end
