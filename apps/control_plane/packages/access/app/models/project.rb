class Project < Access::Record
  has_many :memberships, dependent: :restrict_with_error
  has_many :users, through: :memberships
  has_many :personal_access_tokens, dependent: :restrict_with_error
  has_many :invitations, dependent: :destroy

  validates :name, presence: true

  def self.visible_to(user)
    return none unless user
    return all if user.system_admin?

    joins(:memberships).where(memberships: { user_id: user.id }).distinct
  end
end
