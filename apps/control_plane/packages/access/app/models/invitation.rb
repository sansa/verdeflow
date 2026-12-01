# An invitation for someone without an account to join a project. Only a SHA-256
# of the secret is stored; the secret is returned once to the inviting
# maintainer. Accepting creates the account with the invited email, adds the
# membership, and closes the invitation, all in one transaction. lab_operator is
# never invitable: a new account is not approved as a lab operator.
class Invitation < Access::Record
  ROLES = %w[viewer researcher project_maintainer].freeze
  TTL = 7.days
  SECRET_PREFIX = "vfinv_".freeze

  class Invalid < StandardError; end
  class AccountExists < StandardError; end

  belongs_to :project
  belongs_to :invited_by, class_name: "User"
  belongs_to :accepted_by, class_name: "User", optional: true

  normalizes :email_address, with: ->(e) { e.strip.downcase }

  validates :email_address, presence: true, format: { with: URI::MailTo::EMAIL_REGEXP }
  validates :role, inclusion: { in: ROLES, message: "%{value} cannot be granted by invitation" }
  validates :token_digest, presence: true, uniqueness: true
  validates :expires_at, presence: true

  scope :open, -> { where(accepted_at: nil, revoked_at: nil) }

  def self.digest(secret) = Digest::SHA256.hexdigest(secret.to_s)

  # Issues an invitation, replacing any open one for the same project and email.
  # Returns [invitation, secret].
  def self.issue!(project:, email_address:, role:, invited_by:)
    secret = SECRET_PREFIX + SecureRandom.urlsafe_base64(32)
    invitation = transaction do
      open.where(project: project, email_address: email_address.to_s.strip.downcase).find_each(&:revoke!)
      create!(project: project, email_address: email_address, role: role, invited_by: invited_by,
        token_digest: digest(secret), expires_at: Time.current + TTL)
    end
    [ invitation, secret ]
  end

  # The open, unexpired invitation for a secret. Raises Invalid otherwise, without
  # distinguishing unknown, expired, revoked, or used.
  def self.find_usable!(secret)
    invitation = open.find_by(token_digest: digest(secret))
    raise Invalid, "invitation is not valid" if invitation.nil? || invitation.expired?

    invitation
  end

  def expired?(at: Time.current) = expires_at <= at

  def state
    return "accepted" if accepted_at
    return "revoked" if revoked_at
    expired? ? "expired" : "pending"
  end

  def revoke!
    update!(revoked_at: Time.current) if accepted_at.nil? && revoked_at.nil?
  end

  # Creates the account and membership. Raises AccountExists if an account with
  # this email now exists (it should be added as a member instead), Invalid if the
  # invitation was used or revoked meanwhile, or RecordInvalid for a bad password.
  def accept!(password:, password_confirmation:)
    transaction do
      lock!
      raise Invalid, "invitation is not valid" if accepted_at || revoked_at || expired?
      raise AccountExists, "an account already exists for this email" if User.exists?(email_address: email_address)

      user = User.create!(email_address: email_address, password: password, password_confirmation: password_confirmation)
      project.memberships.create!(user: user, role: role)
      update!(accepted_at: Time.current, accepted_by: user)
      user
    end
  end
end
