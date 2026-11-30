require "test_helper"

class Resources::LeaseAndGrantTest < ActiveSupport::TestCase
  setup do
    host = Resources::Host.create!(resource_id: "reg:host/pi-01", role: "target", state: "available")
    instrument = Resources::Instrument.create!(resource_id: "reg:instrument/m-01", host: host, model: "Meter")
    @ref = "reg:channel/a"
    channel = Resources::Channel.create!(resource_id: @ref, instrument: instrument, capability: {
      "measurement_class" => "hardware_measured", "observable" => "power", "boundary" => "ac_wall",
      "clock" => { "source" => "ntp_disciplined", "alignable" => true },
      "channels" => [ { "id" => "ch_p", "quantity" => "power", "unit" => "W" } ]
    })
    channel.transition_to!(:commissioning)
    channel.transition_to!(:available)
    @reservation = Resources::Reservation.reserve!(resource_refs: [ @ref ], held_by: "run:x")
  end

  def issue(lease, machine: "machine-A", operations: %w[prepare start stop], ttl: 1.hour)
    lease.issue_grant!(machine_identity: machine, role: "target", attempt_ref: "attempt-1",
      resource_refs: [ @ref ], operations: operations, ttl: ttl)
  end

  test "leases take monotonically increasing fencing tokens and supersede the prior lease" do
    first = @reservation.acquire_lease!(ttl: 1.hour)
    second = @reservation.acquire_lease!(ttl: 1.hour)

    assert_operator second.fencing_token, :>, first.fencing_token
    assert_equal "expired", first.reload.state
    assert first.fenced?
    assert_not second.fenced?
    assert_equal second, @reservation.current_lease
  end

  test "an issued grant stores only a hash and authorizes a permitted operation" do
    lease = @reservation.acquire_lease!(ttl: 1.hour)
    grant, secret = issue(lease)

    assert secret.start_with?("vfgrant_")
    assert_not_equal secret, grant.token_digest
    assert_nil Resources::AttemptGrant.find_by(token_digest: secret)
    assert_equal grant, Resources::AttemptGrant.authorize!(secret: secret, machine_identity: "machine-A", operation: "start", resource_ref: @ref)
  end

  test "expired, revoked, wrong-machine, wrong-operation, and wrong-resource grants are refused" do
    lease = @reservation.acquire_lease!(ttl: 1.hour)
    grant, secret = issue(lease)

    assert_raises(Resources::AttemptGrant::WrongMachine) do
      Resources::AttemptGrant.authorize!(secret: secret, machine_identity: "machine-B", operation: "start")
    end
    assert_raises(Resources::AttemptGrant::NotPermitted) do
      Resources::AttemptGrant.authorize!(secret: secret, machine_identity: "machine-A", operation: "delete")
    end
    assert_raises(Resources::AttemptGrant::NotPermitted) do
      Resources::AttemptGrant.authorize!(secret: secret, machine_identity: "machine-A", operation: "start", resource_ref: "reg:channel/other")
    end
    assert_raises(Resources::AttemptGrant::Expired) do
      Resources::AttemptGrant.authorize!(secret: secret, machine_identity: "machine-A", operation: "start", at: 2.hours.from_now)
    end
    grant.revoke!
    assert_raises(Resources::AttemptGrant::Revoked) do
      Resources::AttemptGrant.authorize!(secret: secret, machine_identity: "machine-A", operation: "start")
    end
    assert_raises(Resources::AttemptGrant::Unknown) do
      Resources::AttemptGrant.authorize!(secret: "vfgrant_bogus", machine_identity: "machine-A", operation: "start")
    end
  end

  test "a replayed grant whose lease was fenced by a newer lease is refused" do
    old_lease = @reservation.acquire_lease!(ttl: 1.hour)
    _, secret = issue(old_lease)
    # A reassignment acquires a new lease, fencing the old one.
    @reservation.acquire_lease!(ttl: 1.hour)

    assert_raises(Resources::AttemptGrant::Fenced) do
      Resources::AttemptGrant.authorize!(secret: secret, machine_identity: "machine-A", operation: "start")
    end
  end

  test "the reconciler quarantines resources and records the recovery outcome for an expired lease" do
    lease = @reservation.acquire_lease!(ttl: 1.hour)
    _, secret = issue(lease)
    lease.update_column(:expires_at, 1.hour.ago)

    recovered = Resources::LeaseReconciler.run!
    assert_equal [ lease.id ], recovered.map(&:id)

    assert_equal "expired", lease.reload.state
    assert_equal "quarantined", lease.recovery_outcome
    assert_not_nil lease.recovered_at
    assert_equal "quarantined", @reservation.reload.state
    assert_raises(Resources::AttemptGrant::Revoked) do
      Resources::AttemptGrant.authorize!(secret: secret, machine_identity: "machine-A", operation: "start")
    end
    assert_equal 1, AuditEvent.where(action: "lease:recover").count
  end
end
