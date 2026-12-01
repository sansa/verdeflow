class User < Access::Record
  has_secure_password
  has_many :sessions, dependent: :destroy
  has_many :memberships, dependent: :destroy
  has_many :projects, through: :memberships
  has_many :personal_access_tokens, dependent: :destroy

  normalizes :email_address, with: ->(e) { e.strip.downcase }

  PASSWORD_MIN_LENGTH = 12

  validates :email_address, presence: true, uniqueness: true
  validates :password, length: { minimum: PASSWORD_MIN_LENGTH }, allow_nil: true

  scope :enabled, -> { where(disabled_at: nil) }

  def disabled? = disabled_at.present?

  # Disables the account: it can no longer sign in, and its sessions and personal
  # tokens stop working immediately. Kept (not deleted) so audit history keeps
  # its actor.
  def disable!
    transaction do
      update!(disabled_at: Time.current)
      sessions.destroy_all
      personal_access_tokens.where(revoked_at: nil).update_all(revoked_at: Time.current)
    end
  end

  def enable!
    update!(disabled_at: nil)
  end
end
