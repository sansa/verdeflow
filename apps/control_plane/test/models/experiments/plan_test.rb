require "test_helper"

class Experiments::PlanTest < ActiveSupport::TestCase
  test "requires a title and receives a stable public ID" do
    assert_not Experiments::Plan.new(title: " ").valid?

    plan = Experiments::Plan.create!(title: "Pi baseline", project: Project.create!(name: "Research"))
    assert_match(/\A[0-9a-f-]{36}\z/, plan.reload.public_id)
  end
end
