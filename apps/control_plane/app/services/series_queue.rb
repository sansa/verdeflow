# A queue of series (#26): series added with `queue: true` wait in the
# `queued` state and start one at a time, oldest first, once no series is
# pending or running anywhere. The control plane drives one lab, so a queued
# series never overlaps another series on the same machines and instruments.
#
# advance! is called when a series ends (SeriesExecutionJob) and when one is
# queued, and every minute by SeriesQueueJob, so a restart or a crashed job
# cannot leave the queue stalled. A transaction-level advisory lock makes
# concurrent calls start at most one series.
module SeriesQueue
  LOCK_KEY = 26_001

  module_function

  # Starts the oldest queued series if none is active. Returns it, or nil.
  def advance!
    Experiments::Series.transaction do
      Experiments::Series.connection.execute("SELECT pg_advisory_xact_lock(#{LOCK_KEY})")
      next nil if Experiments::Series.where(state: %w[pending running]).exists?

      series = queued.lock.first
      next nil unless series

      series.update!(state: "pending")
      SeriesExecutionJob.perform_later(series.public_id)
      series
    end
  end

  def queued = Experiments::Series.where(state: "queued").order(:created_at, :id)

  # 1-based place in the queue, or nil when the series is not queued.
  def position(series)
    return nil unless series.state == "queued"

    queued.where("created_at < ? OR (created_at = ? AND id <= ?)", series.created_at, series.created_at, series.id).count
  end
end
