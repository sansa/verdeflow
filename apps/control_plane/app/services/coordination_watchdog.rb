# Recovers agent attempts whose participants went silent (#36). Run every 30 s
# by CoordinationWatchdogJob (config/recurring.yml). Agents report at lifecycle
# points, not continuously, so silence is judged against deadlines derived from
# the run itself:
#
# - lease expired: Resources::LeaseReconciler quarantines the reservation and
#   revokes grants; the attempt fails with `lease_expired`.
# - never started: a pending attempt older than the ready timeout fails with
#   `participants_never_started`; nothing was acquiring, so the channel is freed.
# - heartbeat missed: a participant that sends heartbeats (and has not yet
#   completed) with no report for the heartbeat timeout fails the attempt with
#   `heartbeat_missed`, naming only that participant. This catches silence in
#   seconds rather than after the window plus grace.
# - silent: a running attempt with no participant report for its measurement
#   window plus the grace period fails with `participant_silent` (agents that
#   do not send heartbeats).
#
# Cleanup is uncertain when a collector started acquiring but never finalized
# (the device may still be acquiring or in an odd state): the reservation's
# channels are then quarantined for a lab operator instead of being freed.
# Every recovery is recorded as a `control` participant event and audited; late
# reports from the silent agents are refused afterwards (attempt_concluded).
class CoordinationWatchdog
  ACTIVE_STATES = %w[pending running].freeze
  DEFAULT_WINDOW_S = 5

  def self.run!(at: Time.current)
    new(at).run!
  end

  def initialize(at)
    @at = at
    @grace_s = Rails.configuration.x.watchdog_grace_s
    @ready_timeout_s = Rails.configuration.x.watchdog_ready_timeout_s
    @heartbeat_timeout_s = Rails.configuration.x.watchdog_heartbeat_timeout_s
  end

  def run!
    recovered = Resources::LeaseReconciler.run!(at: @at)
    lease_attempts = Resources::AttemptGrant.where(lease_id: recovered.map(&:id)).distinct.pluck(:attempt_ref)
    outcomes = []
    candidate_attempts.find_each do |attempt|
      missed = nil
      reason =
        if lease_attempts.include?(attempt.public_id) then "lease_expired"
        elsif never_started?(attempt) then "participants_never_started"
        elsif (missed = heartbeat_missed(attempt)).any? then "heartbeat_missed"
        elsif silent?(attempt) then "participant_silent"
        end
      outcomes << recover!(attempt, reason, silent: reason == "heartbeat_missed" ? missed : nil) if reason
    end
    outcomes
  end

  private
    def candidate_attempts
      refs = Resources::AttemptGrant.distinct.pluck(:attempt_ref)
      Experiments::Attempt.where(state: ACTIVE_STATES, public_id: refs).includes(run: :manifest)
    end

    def never_started?(attempt)
      attempt.state == "pending" && attempt.created_at < @at - @ready_timeout_s.seconds
    end

    # Participants that have sent heartbeats, have not completed, and whose last
    # report is older than the heartbeat timeout.
    def heartbeat_missed(attempt)
      return [] unless attempt.state == "running"

      coordination = Coordination.new(attempt)
      coordination.participants.keys.select do |role|
        coordination.heartbeats(role).any? && !coordination.completed?(role) &&
          coordination.last_report_at(role) < @at - @heartbeat_timeout_s.seconds
      end
    end

    def silent?(attempt)
      return false unless attempt.state == "running"

      last = Experiments::ParticipantEvent.where(attempt_id: attempt.id).maximum(:received_at) || attempt.started_at
      window = attempt.run.manifest.content&.dig("method", "measurement_window_s") || DEFAULT_WINDOW_S
      last.nil? || last < @at - (window.to_f + @grace_s).seconds
    end

    def recover!(attempt, reason, silent: nil)
      attempt.with_lock do
        return nil unless ACTIVE_STATES.include?(attempt.state)

        coordination = Coordination.new(attempt)
        silent ||= coordination.participants.keys.reject { |role| coordination.completed?(role) }
        uncertain = reason == "lease_expired" ||
          coordination.participants.key?("collector") && coordination.started?("collector") && !coordination.completed?("collector")

        attempt.transition_to!(:failed)
        Resources::AttemptGrant.where(attempt_ref: attempt.public_id, state: "active").update_all(state: "revoked")
        quarantined = uncertain ? quarantine_run!(attempt.run) : []
        RunConclusion.conclude!(attempt.reload) # fails the run; frees any reservation still active

        detail = { "reason" => reason, "silent" => silent, "quarantined" => quarantined }
        Experiments::ParticipantEvent.create!(attempt_id: attempt.id, role: "control", machine_identity: "control-plane",
          operation: "watchdog_fail", received_at: @at, payload: detail)
        AuditEvent.record!(actor: nil, project: nil, action: "watchdog:fail", outcome: "allowed", resource: attempt)
        detail.merge("attempt_id" => attempt.public_id)
      end
    end

    def quarantine_run!(run)
      reservations = Resources::Reservation.where(held_by: "run:#{run.public_id}", state: %w[active quarantined])
      refs = reservations.flat_map do |reservation|
        reservation.state == "active" ? reservation.quarantine! : reservation.claims.pluck(:resource_ref)
      end
      # A reservation the lease reconciler already quarantined has its channels quarantined too.
      refs.uniq.each do |ref|
        channel = Resources::Channel.find_by(resource_id: ref)
        channel.transition_to!(:quarantined) if channel && Resources::Channel::TRANSITIONS.fetch(channel.state, []).include?("quarantined")
      end
      refs.uniq.select { |ref| Resources::Channel.find_by(resource_id: ref)&.state == "quarantined" }
    end
end
