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
end
