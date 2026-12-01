# Runs the coordination watchdog (see CoordinationWatchdog); scheduled every 30 s
# in config/recurring.yml.
class CoordinationWatchdogJob < ApplicationJob
  queue_as :default

  def perform
    outcomes = CoordinationWatchdog.run!
    Rails.logger.info("coordination watchdog recovered #{outcomes.size} attempt(s)") if outcomes.any?
  end
end
