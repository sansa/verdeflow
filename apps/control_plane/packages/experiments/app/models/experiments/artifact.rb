class Experiments::Artifact < Experiments::Record
  STATES = %w[pending sealed rejected].freeze
  DIGEST_FORMAT = /\A[0-9a-f]{64}\z/

  belongs_to :run, class_name: "Experiments::Run", inverse_of: :artifacts
  belongs_to :attempt, class_name: "Experiments::Attempt", optional: true

  validates :kind, presence: true
  validates :storage_key, presence: true, uniqueness: true
  validates :expected_bytes, numericality: { only_integer: true, greater_than: 0 }
  validates :expected_sha256, format: { with: DIGEST_FORMAT }
  validates :sha256, format: { with: DIGEST_FORMAT }, allow_nil: true
  validates :state, inclusion: { in: STATES }

  scope :sealed, -> { where(state: "sealed") }
  # Only sealed artifacts are trustworthy evidence; pending and rejected uploads
  # must never be analyzed as valid data.
  scope :usable_as_evidence, -> { sealed }

  # Finalizes an upload by verifying the delivered bytes against the declared
  # size and checksum. A truncated, oversized, or mismatched upload is recorded
  # as rejected and stays unusable; only an exact match seals the artifact.
  def seal!(byte_size:, sha256:)
    reason = integrity_failure(byte_size, sha256)
    if reason
      update!(byte_size: byte_size, sha256: sha256, state: "rejected", rejected_reason: reason, sealed_at: nil)
    else
      update!(byte_size: byte_size, sha256: sha256, state: "sealed", rejected_reason: nil, sealed_at: Time.current)
    end
    self
  end

  def sealed?
    state == "sealed"
  end

  private
    def integrity_failure(byte_size, sha256)
      return "size_mismatch" unless byte_size.to_i == expected_bytes
      return "checksum_mismatch" unless sha256 == expected_sha256

      nil
    end
end
