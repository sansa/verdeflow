require "test_helper"

class Access::PolicyTest < ActiveSupport::TestCase
  test "project roles and global approvals have distinct permissions" do
    project = Project.create!(name: "Policy lab")
    roles = {}
    %w[viewer researcher project_maintainer lab_operator].each do |role|
      user = User.create!(email_address: "#{role}@example.test", password: "a-very-long-secret",
        lab_operator: role == "lab_operator")
      Membership.create!(user: user, project: project, role: role)
      roles[role] = Access::Policy.new(user, project)
    end
    admin = User.create!(email_address: "admin@example.test", password: "a-very-long-secret", system_admin: true)

    assert roles.fetch("viewer").permits_scope?("experiments:read")
    assert_not roles.fetch("viewer").permits_scope?("experiments:write")
    assert roles.fetch("researcher").permits_scope?("experiments:write")
    assert_not roles.fetch("researcher").manage_members?
    assert roles.fetch("project_maintainer").manage_members?
    assert_not roles.fetch("project_maintainer").operate_lab?
    assert roles.fetch("lab_operator").operate_lab?
    assert_not roles.fetch("lab_operator").permits_scope?("experiments:write")
    assert Access::Policy.new(admin, project).manage_members?
    assert_not Access::Policy.new(admin, project).operate_lab?
  end
end
