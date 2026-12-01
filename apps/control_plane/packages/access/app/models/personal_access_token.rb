class PersonalAccessToken < Access::Record
  PREFIX = "vfpat".freeze
  SCOPES = %w[experiments:read experiments:write artifacts:read].freeze
  MAX_LIFETIME = 90.days

  belongs_to :user
  belongs_to :project

  validates :name, presence: true
  validates :token_digest, format: { with: /\A[0-9a-f]{64}\z/ }
  validates :scopes, presence: true
  validates :expires_at, presence: true
  validate :scopes_are_permitted
  validate :expiry_is_bounded, on: :create

  def self.issue!(user:, project:, name:, scopes:, expires_at:)
    public_id = SecureRandom.uuid
    raw = "#{PREFIX}_#{public_id}_#{SecureRandom.urlsafe_base64(32, false)}"
    record = create!(user: user, project: project, name: name, public_id: public_id,
      token_digest: Digest::SHA256.hexdigest(raw), scopes: scopes, expires_at: expires_at)
    [ record, raw ]
  end

  def self.authenticate(raw)
    match = /\Avfpat_([0-9a-f-]{36})_[A-Za-z0-9_-]{43}\z/.match(raw.to_s)
    return unless match

    record = find_by(public_id: match[1])
    return unless record && ActiveSupport::SecurityUtils.secure_compare(record.token_digest, Digest::SHA256.hexdigest(raw))
    return if record.revoked_at || record.expires_at <= Time.current || record.user.disabled?
    return unless Access::Policy.new(record.user, record.project).permits_any?(record.scopes)

    record.update_column(:last_used_at, Time.current)
    record
  end

  def permits?(scope)
    scopes.include?(scope) && Access::Policy.new(user, project).permits_scope?(scope)
  end

  def revoke!
    update!(revoked_at: Time.current)
  end

  private
    def scopes_are_permitted
      return errors.add(:scopes, "must be an array") unless scopes.is_a?(Array)
      return errors.add(:scopes, "contains an unknown scope") unless (scopes - SCOPES).empty?
      return unless user && project

      errors.add(:scopes, "exceed current project permissions") unless scopes.all? { |scope| Access::Policy.new(user, project).permits_scope?(scope) }
    end

    def expiry_is_bounded
      return unless expires_at

      errors.add(:expires_at, "must be in the future and within 90 days") unless expires_at > Time.current && expires_at <= MAX_LIFETIME.from_now
    end
end
