# Concludes a run once its attempt is terminal: the run becomes finished (the
# attempt succeeded) or failed (it failed), and the run's channel reservation is
# released so the instruments are free for the next run. Idempotent: concluding
# an already-concluded run changes nothing. Used by the agent events endpoint
# (complete / fail) and the agent measurement upload (finalize).
module RunConclusion
  def self.conclude!(attempt)
    run = attempt.run
    target = { "succeeded" => "finished", "failed" => "failed" }[attempt.state]
    return if target.nil? # the attempt is not terminal (or was cancelled; cancel releases on its own)

    ActiveRecord::Base.transaction do
      run.transition_to!(target) if run.state == "active"
      Resources::Reservation.where(held_by: "run:#{run.public_id}", state: "active").find_each(&:release!)
    end
  end
end
