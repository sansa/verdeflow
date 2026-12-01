class Experiments::Result < Experiments::Record
  OUTCOMES = %w[valid partial failed].freeze
  CLASSES = %w[hardware_measured software_estimated simulated imported].freeze
  DIGEST_FORMAT = /\A[0-9a-f]{64}\z/

  # Raised when a different document is ingested for an analysis version that
  # already exists; a prior analysis version is never overwritten.
  class VersionConflict < StandardError; end

  belongs_to :run, class_name: "Experiments::Run", inverse_of: :results
  belongs_to :attempt, class_name: "Experiments::Attempt"
  belongs_to :artifact, class_name: "Experiments::Artifact", optional: true

  validates :measurement_outcome, inclusion: { in: OUTCOMES }
  validates :measurement_class, inclusion: { in: CLASSES }
  validates :analysis_method, :analysis_version, presence: true
  validates :content_sha256, format: { with: DIGEST_FORMAT }
  validate :document_is_object

  # Persists a computed result for an attempt. Idempotent when the same analysis
  # version is re-ingested with identical content; a differing document for an
  # existing version raises VersionConflict; a new analysis version is a new row
  # that preserves prior versions. Returns [result, created_boolean].
  def self.ingest!(attempt:, document:, artifact: nil)
    digest = Digest::SHA256.hexdigest(JSON.generate(document, rfc8785: true))
    provenance = document.fetch("provenance", {})
    method = provenance["analysis_method"]
    version = provenance["analysis_version"]

    attempt.with_lock do
      existing = where(attempt_id: attempt.id, analysis_method: method, analysis_version: version).first
      if existing
        return [ existing, false ] if existing.content_sha256 == digest

        raise VersionConflict, "analysis #{method}@#{version} already recorded for this attempt"
      end

      result = create!(
        run: attempt.run, attempt: attempt, artifact: artifact,
        measurement_outcome: document["measurement_outcome"],
        measurement_class: document["measurement_class"],
        observable: document["observable"], boundary: document["boundary"],
        gross_energy_j: document["gross_energy_j"],
        analysis_method: method, analysis_version: version,
        content_sha256: digest, document: document
      )
      [ result, true ]
    end
  end

  # Coverage lives inside the result document; surfaced so clients can show
  # quality without fetching the full document.
  def coverage
    document.is_a?(Hash) ? document["coverage"] : nil
  end

  private
    def document_is_object
      errors.add(:document, "must be a JSON object") unless document.is_a?(Hash)
    end
end
