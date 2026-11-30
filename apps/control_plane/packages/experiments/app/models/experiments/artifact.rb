class Experiments::Artifact < Experiments::Record
  belongs_to :run, class_name: "Experiments::Run", inverse_of: :artifacts

  validates :kind, presence: true
end
