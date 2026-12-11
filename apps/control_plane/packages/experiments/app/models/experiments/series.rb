# A series runs a manifest's repetitions in a fixed, recorded order (#26). With
# an idle baseline each repetition is a pair: a loaded run and a baseline run
# (the target running, no load), compared by power so net energy per request
# can be reported. Pair order alternates, or is shuffled reproducibly from
# `ordering.seed` when `ordering.randomize` is set, so slow drift in the host's
# background load does not bias one condition.
class Experiments::Series < Experiments::Record
  self.table_name = "experiments_series"

  # queued: waiting in SeriesQueue for every other series to end.
  STATES = %w[queued pending running finished failed cancelled].freeze
  ACTIVE = %w[queued pending running].freeze

  belongs_to :manifest, class_name: "Experiments::Manifest"
  has_many :runs, -> { order(:series_position) }, class_name: "Experiments::Run", foreign_key: :series_id,
    inverse_of: :series, dependent: :restrict_with_error

  # A short tag to group and filter series and their runs (e.g. "desktop", "pilot").
  LABEL_FORMAT = /\A[a-z0-9][a-z0-9._-]{0,39}\z/

  validates :state, inclusion: { in: STATES }
  validates :name, presence: true, length: { maximum: 80 }
  validates :label, format: { with: LABEL_FORMAT, message: "must be 1–40 lowercase letters, digits, '.', '_' or '-'" }, allow_nil: true
  before_validation :default_name, on: :create

  # Labels are compared as typed tags: trimmed, lower case, spaces as hyphens; blank is none.
  def self.normalize_label(value)
    value.to_s.strip.downcase.gsub(/\s+/, "-").presence
  end

  def label=(value)
    super(self.class.normalize_label(value))
  end

  def name=(value)
    super(value.to_s.strip.presence)
  end
  validates :repetitions, numericality: { only_integer: true, greater_than: 0, less_than_or_equal_to: 50 }

  # The execution order: [{position, condition, repetition, request_index?}].
  #
  # A mix series runs one loaded run per repetition. A per-request profile
  # (`requests:` the mix size) runs one loaded run per request of the mix per
  # repetition, all sharing that repetition's idle baseline; the request order
  # rotates between repetitions so no request always runs first or last.
  #
  # With `prime: true` the plan starts with a prime run (repetition 0) that warms
  # a freshly started service before anything is measured.
  def self.plan_for(repetitions:, baseline:, randomize: false, seed: nil, requests: nil, prime: false)
    rng = Random.new(seed || 0)
    position = 0
    primer = prime ? [ { "position" => (position += 1), "condition" => "prime", "repetition" => 0 } ] : []
    primer + (1..repetitions).flat_map do |repetition|
      loads = requests ? (0...requests).map { |i| [ "load", i ] } : [ [ "load", nil ] ]
      loads = loads.rotate(repetition - 1) if requests
      loads = loads.shuffle(random: rng) if requests && randomize
      steps = baseline ? [ [ "baseline", nil ] ] + loads : loads
      # Baseline first or last: alternate by default; shuffle reproducibly on request.
      steps = steps.rotate(1) if baseline && (randomize ? rng.rand(2) == 1 : repetition.even?)
      steps.map do |condition, request_index|
        step = { "position" => (position += 1), "condition" => condition, "repetition" => repetition }
        request_index.nil? ? step : step.merge("request_index" => request_index)
      end
    end
  end

  def self.for_manifest!(manifest, created_by_id:, repetitions: nil, queued: false, name: nil, label: nil)
    content = manifest.content || {}
    baseline = content.dig("method", "baseline") == "idle"
    count = (repetitions || content["repetitions"] || 1).to_i
    ordering = content["ordering"] || {}
    profile = content.dig("method", "profile") == "per_request" ? Array(content.dig("workload", "config", "requests")).size : nil
    create!(manifest: manifest, repetitions: count, baseline: baseline, created_by_id: created_by_id, state: queued ? "queued" : "pending",
      name: name, label: label,
      plan: plan_for(repetitions: count, baseline: baseline, randomize: ordering["randomize"] == true, seed: ordering["seed"],
        requests: profile, prime: content.dig("method", "series_warmup_s").to_f.positive?))
  end

  def total = plan.size
  def active? = ACTIVE.include?(state)
  def next_step = plan[position]

  private
    # "Series N": the series' place among its manifest's series.
    def default_name
      self.name ||= "Series #{Experiments::Series.where(manifest_id: manifest_id).count + 1}"
    end
end
