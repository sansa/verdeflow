require "test_helper"

class Resources::ReservationTest < ActiveSupport::TestCase
  def capability
    {
      "measurement_class" => "hardware_measured", "observable" => "power", "boundary" => "ac_wall",
      "clock" => { "source" => "ntp_disciplined", "alignable" => true },
      "channels" => [ { "id" => "ch_p", "quantity" => "power", "unit" => "W" } ]
    }
  end

  setup do
    @host = Resources::Host.create!(resource_id: "reg:host/pi-01", role: "target", state: "available")
    @instrument = Resources::Instrument.create!(resource_id: "reg:instrument/m-01", host: @host, model: "Meter")
    @a = commissioned_channel("reg:channel/a")
    @b = commissioned_channel("reg:channel/b")
  end

  def commissioned_channel(ref)
    channel = Resources::Channel.create!(resource_id: ref, instrument: @instrument, capability: capability)
    channel.transition_to!(:commissioning)
    channel.transition_to!(:available)
    ref
  end

  test "reserves every resource atomically and records active claims" do
    reservation = Resources::Reservation.reserve!(resource_refs: [ @a, @b, "reg:host/pi-01" ], held_by: "run:x")
    assert_equal "active", reservation.state
    assert_equal [ @a, @b, "reg:host/pi-01" ].sort, reservation.claims.active.pluck(:resource_ref).sort
  end

  test "a conflicting reservation raises a specific conflict and leaves no partial claims" do
    Resources::Reservation.reserve!(resource_refs: [ @a ])

    error = assert_raises(Resources::Reservation::Conflict) do
      Resources::Reservation.reserve!(resource_refs: [ @b, @a ])
    end
    assert_equal @a, error.resource_ref

    assert_equal 0, Resources::ResourceClaim.active.where(resource_ref: @b).count, "claim for @b must have rolled back"
    assert_equal 1, Resources::Reservation.count, "the failed reservation must not persist"
  end

  test "releasing a reservation frees its resources for re-reservation" do
    first = Resources::Reservation.reserve!(resource_refs: [ @a ])
    first.release!
    assert_equal "released", first.reload.state
    assert_nothing_raised { Resources::Reservation.reserve!(resource_refs: [ @a ]) }
    assert_equal 1, Resources::ResourceClaim.active.where(resource_ref: @a).count
  end

  test "an uncommissioned channel cannot be reserved" do
    pending = Resources::Channel.create!(resource_id: "reg:channel/pending", instrument: @instrument, capability: capability)

    error = assert_raises(Resources::Reservation::ResourceUnavailable) do
      Resources::Reservation.reserve!(resource_refs: [ pending.resource_id ])
    end
    assert_equal "reg:channel/pending", error.resource_ref
    assert_equal 0, Resources::Reservation.count
    assert_equal 0, Resources::ResourceClaim.count
  end

  test "an unknown host reference is unavailable" do
    assert_raises(Resources::Reservation::ResourceUnavailable) do
      Resources::Reservation.reserve!(resource_refs: [ "reg:host/ghost" ])
    end
  end
end
