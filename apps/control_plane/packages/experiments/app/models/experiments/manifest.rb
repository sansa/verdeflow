class Experiments::Manifest < Experiments::Record
  STATES = %w[draft accepted].freeze
  DIGEST_FORMAT = /\A[0-9a-f]{64}\z/

  belongs_to :plan, class_name: "Experiments::Plan", inverse_of: :manifests
  has_many :runs, class_name: "Experiments::Run", foreign_key: :manifest_id, inverse_of: :manifest, dependent: :restrict_with_error

  validates :revision, numericality: { only_integer: true, greater_than: 0 }
  validates :schema_version, presence: true
  validates :canonicalization, inclusion: { in: [ "RFC8785" ] }
  validates :content, presence: true
  validates :content_sha256, format: { with: DIGEST_FORMAT }
  validates :state, inclusion: { in: STATES }
  validates :revision, uniqueness: { scope: :plan_id }
  validate :content_is_object
  validate :acceptance_state_is_consistent
  validate :accepted_record_is_immutable, on: :update

  before_validation :set_content_digest, if: -> { new_record? || will_save_change_to_content? }
  before_destroy :prevent_destroy_if_accepted

  def accept!
    with_lock do
      unless state == "draft"
        errors.add(:state, "is already accepted")
        raise ActiveRecord::RecordInvalid, self
      end

      update!(state: "accepted", accepted_at: Time.current)
    end
  end

  def revise!(content: self.content, schema_version: self.schema_version)
    unless state == "accepted"
      errors.add(:state, "must be accepted before revision")
      raise ActiveRecord::RecordInvalid, self
    end

    plan.with_lock do
      plan.manifests.create!(
        revision: plan.manifests.maximum(:revision).to_i + 1,
        schema_version: schema_version,
        content: content,
        state: "draft"
      )
    end
  end

  def start_repetition!(index:)
    unless state == "accepted"
      errors.add(:state, "must be accepted before a run starts")
      raise ActiveRecord::RecordInvalid, self
    end

    runs.create!(repetition_index: index)
  end

  private
    def set_content_digest
      return unless content.is_a?(Hash)

      self.content_sha256 = Digest::SHA256.hexdigest(JSON.generate(content, rfc8785: true))
    rescue JSON::GeneratorError => error
      errors.add(:content, error.message)
    end

    def content_is_object
      errors.add(:content, "must be a JSON object") unless content.is_a?(Hash)
    end

    def acceptance_state_is_consistent
      errors.add(:accepted_at, "must match acceptance state") if (state == "accepted") != accepted_at.present?
      errors.add(:state, "must begin as draft") if new_record? && state == "accepted"
    end

    def accepted_record_is_immutable
      errors.add(:base, "accepted manifests are immutable") if state_in_database == "accepted"
      errors.add(:state, "cannot return to draft") if state_in_database == "accepted" && state != "accepted"
    end

    def prevent_destroy_if_accepted
      return unless state == "accepted"

      errors.add(:base, "accepted manifests are immutable")
      throw :abort
    end
end
