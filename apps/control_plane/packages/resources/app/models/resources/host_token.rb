# A device agent's long-lived credential (#35, first slice before mTLS): bound
# to one host, valid until revoked. The raw token is shown once; only its
# SHA-256 digest is stored. The agent presents it as a Bearer token on its
# heartbeat, which is how it picks up the participant roles assigned to it.
class Resources::HostToken < Resources::Record
  PREFIX = "vfdev".freeze
  FORMAT = /\Avfdev_([0-9a-f-]{36})_[A-Za-z0-9_-]{43}\z/

  belongs_to :host, class_name: "Resources::Host", inverse_of: :tokens

  validates :name, presence: true
  validates :token_digest, format: { with: /\A[0-9a-f]{64}\z/ }

  scope :active, -> { where(revoked_at: nil) }

  # Returns [token, raw_secret].
  def self.issue!(host:, name:, created_by: nil)
    public_id = SecureRandom.uuid
    raw = "#{PREFIX}_#{public_id}_#{SecureRandom.urlsafe_base64(32, false)}"
    token = create!(host: host, name: name, public_id: public_id, created_by_id: created_by&.id,
      token_digest: Digest::SHA256.hexdigest(raw))
    [ token, raw ]
  end

  # The active token for a raw secret, or nil (unknown, malformed, or revoked).
  def self.authenticate(raw)
    match = FORMAT.match(raw.to_s)
    return unless match

    token = find_by(public_id: match[1])
    return unless token && ActiveSupport::SecurityUtils.secure_compare(token.token_digest, Digest::SHA256.hexdigest(raw))
    return if token.revoked_at

    token
  end

  def revoke!
    update!(revoked_at: Time.current) unless revoked_at
  end
end
