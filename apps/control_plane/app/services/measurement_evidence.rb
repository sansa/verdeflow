# Seals a measurement's evidence as run artifacts: the exact bytes stored are
# the bytes whose size and digest are verified, so a sealed artifact is the
# evidence a result is computed from. Shared by the one-click execution job and
# the agent measurement upload.
module MeasurementEvidence
  CANONICAL_KIND = "canonical_samples".freeze
  NATIVE_KIND = "native_samples".freeze

  # Returns [artifact, bytes].
  def self.seal!(run:, attempt:, kind:, document:, boundary: nil)
    bytes = JSON.generate(document)
    digest = Digest::SHA256.hexdigest(bytes)
    artifact = run.artifacts.create!(
      kind: kind, attempt: attempt, measurement_boundary: boundary,
      expected_bytes: bytes.bytesize, expected_sha256: digest,
      storage_key: "artifacts/#{SecureRandom.uuid}"
    )
    artifact.seal!(byte_size: bytes.bytesize, sha256: digest)
    [ artifact, bytes ]
  end

  def self.seal_canonical!(run:, attempt:, canonical:)
    seal!(run: run, attempt: attempt, kind: CANONICAL_KIND, document: canonical,
      boundary: canonical.dig("stream", "boundary"))
  end
end
