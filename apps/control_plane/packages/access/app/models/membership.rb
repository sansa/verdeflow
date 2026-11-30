class Membership < Access::Record
  ROLES = %w[viewer researcher project_maintainer lab_operator].freeze

  belongs_to :user
  belongs_to :project

  validates :role, inclusion: { in: ROLES }
  validates :user_id, uniqueness: { scope: :project_id }
  validate :operator_must_be_approved

  private
    def operator_must_be_approved
      errors.add(:role, "requires lab operator approval") if role == "lab_operator" && !user&.lab_operator?
    end
end
