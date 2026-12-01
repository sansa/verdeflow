# Starts a research repetition of an accepted manifest and its first attempt
# (shared by POST .../runs and the series job). When the manifest declares
# measurement instruments, their channels are reserved atomically and a lease
# is acquired before the run exists; an uncommissioned or already-held channel
# fails the start and creates no run. Then an opaque attempt grant is issued per
# declared participant role (target, collector, load generator).
class RunStarter
  LEASE_TTL = 1.hour
  ROLE_OPERATIONS = {
    "target" => %w[prepare start progress heartbeat stop complete fail],
    "collector" => %w[prepare start collect heartbeat stop artifact finalize fail],
    "load_generator" => %w[prepare warmup start progress heartbeat stop complete fail]
  }.freeze

  Started = Struct.new(:run, :attempt, :grants, :created) # grants: [[grant, secret], ...]

  def initialize(manifest, actor:, project:, ip_address: nil)
    @manifest = manifest
    @actor = actor
    @project = project
    @ip_address = ip_address
  end

  # Raises Resources::Reservation::ResourceUnavailable / Conflict when a channel
  # cannot be reserved (nothing is created then).
  def start!(repetition_index: nil, series: nil, series_position: nil, condition: "load", baseline_run: nil, request_index: nil)
    created = false
    run = attempt = nil
    grants = []
    @manifest.with_lock do
      existing = @manifest.runs.find_by(repetition_index: repetition_index) if repetition_index
      if existing
        run = existing
        attempt = existing.attempts.order(:sequence).last
      else
        created = true
        index = repetition_index || @manifest.runs.maximum(:repetition_index).to_i + 1
        run = @manifest.start_repetition!(index: index)
        if series
          run.update!(series: series, series_position: series_position, condition: condition, baseline_run: baseline_run,
            request_index: request_index)
        end
        attempt = run.start_attempt!
        reservation = reserve!(run)
        grants = issue_grants!(attempt, reservation) if reservation
      end
    end
    audit("run:create", run) if created
    Started.new(run, attempt, grants, created)
  end

  def self.instrument_refs(manifest)
    content = manifest.content || {}
    Array(content.dig("measurement", "instruments")).filter_map { |instrument| instrument["resource_id"] }.uniq
  end

  def self.held_by(run) = "run:#{run.public_id}"

  private
    def reserve!(run)
      refs = self.class.instrument_refs(@manifest)
      return nil if refs.empty?

      reservation = Resources::Reservation.reserve!(resource_refs: refs, held_by: self.class.held_by(run), project: @project)
      reservation.acquire_lease!(ttl: LEASE_TTL)
      reservation
    end

    def issue_grants!(attempt, reservation)
      lease = reservation.current_lease
      channels = self.class.instrument_refs(@manifest)
      resources = (@manifest.content || {})["resources"] || {}

      participants(resources, channels).map do |role, machine_identity, resource_refs|
        grant, secret = lease.issue_grant!(machine_identity: machine_identity, role: role,
          attempt_ref: attempt.public_id, resource_refs: resource_refs,
          operations: ROLE_OPERATIONS.fetch(role), ttl: LEASE_TTL)
        audit("grant:issue", grant)
        [ grant, secret ]
      end
    end

    def participants(resources, channels)
      specs = []
      specs << [ "target", resources["target"], [ resources["target"] ] ] if resources["target"].present?
      specs << [ "collector", resources["collector_host"], channels + [ resources["collector_host"] ] ] if resources["collector_host"].present?
      specs << [ "load_generator", resources["load_generator"], [ resources["load_generator"] ] ] if resources["load_generator"].present?
      specs
    end

    def audit(action, resource)
      AuditEvent.record!(actor: @actor, project: @project, action: action, outcome: "allowed", resource: resource,
        ip_address: @ip_address)
    end
end
