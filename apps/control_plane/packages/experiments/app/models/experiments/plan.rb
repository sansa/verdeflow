class Experiments::Plan < Experiments::Record
  belongs_to :project
  has_many :manifests, class_name: "Experiments::Manifest", foreign_key: :plan_id, inverse_of: :plan, dependent: :restrict_with_error

  validates :title, presence: true
end
