class AuditEvent < Access::Record
  belongs_to :actor, class_name: "User", optional: true
  belongs_to :project, optional: true

  validates :action, presence: true
  validates :outcome, inclusion: { in: %w[allowed denied] }

  def self.record!(actor:, project:, action:, outcome:, resource: nil, ip_address: nil)
    create!(actor: actor, project: project, action: action, outcome: outcome,
      resource_type: resource&.class&.name, resource_id: resource&.id&.to_s,
      ip_address: ip_address)
  end
end
