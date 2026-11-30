require "test_helper"

# Exercises real cross-connection contention, so transactional fixtures are off
# and rows are cleaned up by hand. Proves the atomic mutual-exclusion guarantee
# comes from PostgreSQL, not process-local locking.
class Resources::ReservationConcurrencyTest < ActiveSupport::TestCase
  self.use_transactional_tests = false

  setup do
    host = Resources::Host.create!(resource_id: "reg:host/pi-con", role: "target", state: "available")
    instrument = Resources::Instrument.create!(resource_id: "reg:instrument/con", host: host, model: "Meter")
    @ref = "reg:channel/contended"
    channel = Resources::Channel.create!(resource_id: @ref, instrument: instrument, capability: {
      "measurement_class" => "hardware_measured", "observable" => "power", "boundary" => "ac_wall",
      "clock" => { "source" => "ntp_disciplined", "alignable" => true },
      "channels" => [ { "id" => "ch_p", "quantity" => "power", "unit" => "W" } ]
    })
    channel.transition_to!(:commissioning)
    channel.transition_to!(:available)
  end

  teardown do
    Resources::ResourceClaim.delete_all
    Resources::Reservation.delete_all
    Resources::ChannelRevision.delete_all
    Resources::Channel.delete_all
    Resources::Instrument.delete_all
    Resources::Host.delete_all
  end

  test "only one of two concurrent reservations for the same resource succeeds" do
    barrier = Concurrent::CyclicBarrier.new(2)

    outcomes = 2.times.map do
      Thread.new do
        ActiveRecord::Base.connection_pool.with_connection do
          barrier.wait
          begin
            Resources::Reservation.reserve!(resource_refs: [ @ref ], held_by: "run:concurrent")
            :reserved
          rescue Resources::Reservation::Conflict
            :conflict
          end
        end
      end
    end.map(&:value)

    assert_equal 1, outcomes.count(:reserved), "exactly one reservation should win"
    assert_equal 1, outcomes.count(:conflict), "the other should lose with a conflict"
    assert_equal 1, Resources::ResourceClaim.active.where(resource_ref: @ref).count
    assert_equal 1, Resources::Reservation.where(state: "active").count
  end
end
