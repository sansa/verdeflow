# Cross-host coordination of one attempt (#13/#36), derived from its recorded
# participant events. The expected participants are the roles the attempt's
# grants were issued to (target, collector, load generator).
#
# - Acknowledgement: a participant acknowledges the attempt with `prepare`; no
#   participant may start until every expected participant has.
# - Clock relation: from a participant's acknowledgement, offset = control-plane
#   receive time - participant source time. The true offset lies within one
#   network round trip of that estimate, so the uncertainty is the round-trip time
#   the participant reports (rtt_s), or unknown, never assumed zero.
# - Measured window: the target's own `start` and `stop` source timestamps, mapped
#   onto the control-plane clock with the target's offset.
# - Completion: the attempt succeeds only when every participant completed: the
#   target / load generator with `complete`, the collector with `finalize`.
# - Verdict: at finalize, what caps the result: a missing or incomplete window,
#   an unknown clock relation, or a participant failure.
class Coordination
  PARTICIPANT_ROLES = %w[target collector load_generator].freeze
  COMPLETION = { "target" => "complete", "load_generator" => "complete", "collector" => "finalize" }.freeze

  attr_reader :attempt

  def initialize(attempt)
    @attempt = attempt
  end

  def participants
    @participants ||= Resources::AttemptGrant.where(attempt_ref: attempt.public_id, role: PARTICIPANT_ROLES)
      .order(:id).pluck(:role, :machine_identity).to_h
  end

  def events
    @events ||= Experiments::ParticipantEvent.where(attempt_id: attempt.id).order(:received_at, :id).to_a
  end

  def reload
    @events = nil
    self
  end

  def events_for(role, operation = nil)
    events.select { |e| e.role == role && (operation.nil? || e.operation == operation) }
  end

  def acknowledged?(role) = events_for(role, "prepare").any?
  def started?(role) = events_for(role, "start").any?
  def completed?(role) = events_for(role, COMPLETION.fetch(role)).any?
  def failed_roles = participants.keys.select { |role| events_for(role, "fail").any? }

  def missing_acknowledgements = participants.keys.reject { |role| acknowledged?(role) }
  def collectors_not_acquiring = participants.keys.select { |role| role == "collector" && !started?(role) }
  def all_complete? = participants.any? && participants.keys.all? { |role| completed?(role) }

  # {offset_s, uncertainty_s, source_utc, received_at} for a role, or nil.
  def clock(role)
    ack = events_for(role, "prepare").find(&:source_utc)
    return nil unless ack

    rtts = events_for(role).filter_map(&:rtt_s)
    { "offset_s" => (ack.received_at - ack.source_utc).to_f.round(6),
      "uncertainty_s" => rtts.min&.round(6),
      "source_utc" => ack.source_utc.utc.iso8601(6), "received_at" => ack.received_at.utc.iso8601(6) }
  end

  # The measured window on the control-plane clock, from the target's own start
  # and stop timestamps; nil without a target participant.
  def window
    return nil unless participants.key?("target")

    start = events_for("target", "start").find(&:source_utc)
    stop = events_for("target", "stop").reverse.find(&:source_utc)
    clock = clock("target")
    to_server = ->(event) { clock && event ? event.source_utc + clock["offset_s"] : nil }
    start_server, stop_server = to_server.call(start), to_server.call(stop)
    {
      "start_utc" => start_server&.utc&.iso8601(6), "stop_utc" => stop_server&.utc&.iso8601(6),
      "duration_s" => (start_server && stop_server ? (stop_server - start_server).to_f.round(6) : nil),
      "uncertainty_s" => clock&.dig("uncertainty_s"),
      "complete" => !!(start_server && stop_server && stop_server > start_server)
    }
  end

  # What caps the collector's result at finalize. collector_t0_utc is the
  # collector stream's origin on the collector's clock (its canonical t0_utc).
  # Returns {cap: success|partial|failed, flags: [...], window_offsets: [a, b] | nil}.
  def verdict(collector_t0_utc:)
    flags = []
    cap = "success"
    if failed_roles.any?
      flags << "participant_failed"
      cap = "failed"
    end
    missing = missing_acknowledgements
    if missing.any?
      flags << "participant_not_acknowledged"
      cap = "failed"
    end

    offsets = nil
    current = window
    if current
      if !current["complete"]
        flags << "window_incomplete"
        cap = worst(cap, "partial")
      else
        collector_clock = clock("collector")
        if collector_clock.nil? || collector_t0_utc.nil?
          flags << "clock_unaligned"
          cap = worst(cap, "partial")
        else
          if current["uncertainty_s"].nil? || collector_clock["uncertainty_s"].nil?
            flags << "clock_unaligned" # the window's placement on the collector's clock is not bounded
            cap = worst(cap, "partial")
          end
          t0_server = Time.iso8601(collector_t0_utc) + collector_clock["offset_s"]
          offsets = [ (Time.iso8601(current["start_utc"]) - t0_server).to_f.round(6),
                      (Time.iso8601(current["stop_utc"]) - t0_server).to_f.round(6) ]
        end
      end
    end
    { "cap" => cap, "flags" => flags.uniq, "window_offsets" => offsets }
  end

  def summary
    {
      "attempt_id" => attempt.public_id, "attempt_state" => attempt.state,
      "participants" => participants.map do |role, machine|
        { "role" => role, "machine_identity" => machine, "acknowledged" => acknowledged?(role),
          "started" => started?(role), "completed" => completed?(role), "failed" => failed_roles.include?(role),
          "clock" => clock(role) }
      end,
      "window" => window,
      "events" => events.map do |e|
        { "role" => e.role, "operation" => e.operation, "source_utc" => e.source_utc&.utc&.iso8601(6),
          "received_at" => e.received_at.utc.iso8601(6), "rtt_s" => e.rtt_s, "command_id" => e.command_id }
      end
    }
  end

  private
    def worst(a, b)
      order = %w[success partial failed]
      order[[ order.index(a), order.index(b) ].max]
    end
end
