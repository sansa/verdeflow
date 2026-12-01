# Seals a measurement's evidence as run artifacts. The bytes are written to the
# EvidenceStore and read back, and the artifact is sealed against the size and
# digest of the bytes as stored, so a sealed artifact is retained evidence whose
# content matches its digest. Shared by the one-click execution job and the
# agent measurement upload.
module MeasurementEvidence
  CANONICAL_KIND = "canonical_samples".freeze
  NATIVE_KIND = "native_samples".freeze

  # The bytes could not be retained intact; no result may be computed from them.
  class NotRetained < StandardError; end

  # Returns [artifact, bytes].
  def self.seal!(run:, attempt:, kind:, document:, boundary: nil)
    bytes = JSON.generate(document)
    digest = Digest::SHA256.hexdigest(bytes)
    artifact = run.artifacts.create!(
      kind: kind, attempt: attempt, measurement_boundary: boundary,
      expected_bytes: bytes.bytesize, expected_sha256: digest,
      storage_key: "artifacts/#{SecureRandom.uuid}"
    )
    EvidenceStore.write!(artifact.storage_key, bytes)
    stored = EvidenceStore.read(artifact.storage_key).to_s
    artifact.seal!(byte_size: stored.bytesize, sha256: Digest::SHA256.hexdigest(stored))
    raise NotRetained, "#{kind} not retained (#{artifact.rejected_reason})" unless artifact.sealed?

    [ artifact, bytes ]
  end

  def self.seal_canonical!(run:, attempt:, canonical:)
    seal!(run: run, attempt: attempt, kind: CANONICAL_KIND, document: canonical,
      boundary: canonical.dig("stream", "boundary"))
  end
end
