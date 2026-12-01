# Byte storage for sealed evidence artifacts, keyed by an artifact's
# storage_key. A local-disk backend under a configurable root
# (VERDEFLOW_ARTIFACT_ROOT; default storage/, or tmp/ in test). An
# S3-compatible backend (MinIO in dev) can implement the same write/read
# interface later (#10).
#
# Writes are atomic (temp file + rename) and stored files are read-only, so a
# reader never sees a partial artifact and evidence is not modified in place.
module EvidenceStore
  KEY_FORMAT = %r{\Aartifacts/[0-9a-f-]{36}\z}

  class InvalidKey < ArgumentError; end

  def self.root
    ENV.fetch("VERDEFLOW_ARTIFACT_ROOT") do
      Rails.env.test? ? Rails.root.join("tmp", "evidence").to_s : Rails.root.join("storage").to_s
    end
  end

  def self.write!(storage_key, bytes)
    path = path_for(storage_key)
    FileUtils.mkdir_p(File.dirname(path))
    temp = "#{path}.#{SecureRandom.hex(4)}.tmp"
    File.binwrite(temp, bytes)
    File.chmod(0o444, temp)
    File.rename(temp, path)
    path
  ensure
    FileUtils.rm_f(temp) if temp && File.exist?(temp)
  end

  # The stored bytes, or nil when nothing was stored under this key.
  def self.read(storage_key)
    path = path_for(storage_key)
    File.exist?(path) ? File.binread(path) : nil
  end

  def self.path_for(storage_key)
    raise InvalidKey, "invalid storage key" unless KEY_FORMAT.match?(storage_key.to_s)

    File.join(root, storage_key)
  end
end
