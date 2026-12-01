# Installation-wide outgoing mail settings, edited by system admins in the UI.
# A single row. The SMTP password is encrypted with Active Record encryption
# (keys in the environment's Rails credentials) and never serialized.
class MailSetting < ApplicationRecord
  AUTHENTICATIONS = VerdeflowMailSettings::AUTHENTICATIONS
  # "addr@host" or "Display Name <addr@host>"
  FROM_FORMAT = /\A(?:[^<>@]+<\s*[^<>\s@]+@[^<>\s@]+\s*>|[^<>\s@]+@[^<>\s@]+)\z/

  encrypts :smtp_password

  belongs_to :updated_by, class_name: "User", optional: true

  normalizes :smtp_address, :smtp_username, :smtp_domain, :from_address, with: ->(value) { value.strip.presence }
  normalizes :smtp_authentication, with: ->(value) { value.strip.presence }

  validates :smtp_address, presence: true, format: { with: /\A[A-Za-z0-9.-]+\z/, message: "must be a host name" }
  validates :smtp_port, numericality: { only_integer: true, in: 1..65_535 }
  validates :from_address, presence: true, format: { with: FROM_FORMAT, message: "must be an email address, optionally with a name" }
  validates :smtp_authentication, inclusion: { in: AUTHENTICATIONS }, allow_nil: true
  validate :authentication_needs_username

  def self.current = first

  def password_set? = read_attribute_before_type_cast(:smtp_password).present?

  # The SMTP password, or nil if it cannot be decrypted (e.g. the credentials'
  # encryption keys were replaced); the admin then has to enter it again.
  def readable_password
    smtp_password
  rescue ActiveRecord::Encryption::Errors::Decryption
    nil
  end

  def password_readable? = !password_set? || !readable_password.nil?

  def smtp_settings
    settings = { address: smtp_address, port: smtp_port, enable_starttls_auto: enable_starttls }
    settings[:domain] = smtp_domain if smtp_domain
    if smtp_username
      settings.merge!(user_name: smtp_username, password: readable_password.to_s,
        authentication: (smtp_authentication || "plain").to_sym)
    end
    settings
  end

  # Never serialize the password, even as ciphertext.
  def serializable_hash(options = nil)
    super((options || {}).merge(except: [ *Array(options&.dig(:except)), "smtp_password" ]))
  end

  private
    def authentication_needs_username
      errors.add(:smtp_authentication, "needs a username") if smtp_authentication && smtp_username.blank?
    end
end
