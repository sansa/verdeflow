# Starts the next queued series if none is active (see SeriesQueue); scheduled
# every minute in config/recurring.yml, so the queue resumes after a restart.
class SeriesQueueJob < ApplicationJob
  queue_as :default

  def perform
    series = SeriesQueue.advance!
    Rails.logger.info("series queue started #{series.public_id}") if series
  end
end
