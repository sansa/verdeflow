class FoundationSmokeJob < ApplicationJob
  queue_as :default

  def perform
    # This job only verifies that the database-backed queue accepts work.
  end
end
