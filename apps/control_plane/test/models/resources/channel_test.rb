require "test_helper"

class Resources::ChannelTest < ActiveSupport::TestCase
  def valid_capability
    {
      "measurement_class" => "hardware_measured",
      "observable" => "raw_current_voltage",
      "boundary" => "dc_rail",
      "clock" => { "source" => "device_monotonic", "alignable" => true },
      "channels" => [
        { "id" => "ch_i", "quantity" => "current", "unit" => "A" },
        { "id" => "ch_v", "quantity" => "voltage", "unit" => "V" }
      ]
    }
  end

  setup do
    @host = Resources::Host.create!(resource_id: "reg:host/pi-01", role: "target")
    @instrument = Resources::Instrument.create!(resource_id: "reg:instrument/otii-01", host: @host, model: "Otii Arc")
  end

  def build_channel(resource_id: "reg:channel/otii-01-main", capability: valid_capability)
    Resources::Channel.create!(resource_id: resource_id, instrument: @instrument, capability: capability)
  end

  test "a valid channel is created with an initial capability revision" do
    channel = build_channel
    assert_equal "planned", channel.state
    assert_equal 1, channel.version
    assert_equal 1, channel.revisions.count
    assert_equal valid_capability, channel.capability_at(1)
  end

  test "an invalid capability descriptor is rejected" do
    bad = valid_capability.merge("observable" => "telepathy")
    channel = Resources::Channel.new(resource_id: "reg:channel/bad", instrument: @instrument, capability: bad)
    assert_not channel.valid?
    assert(channel.errors[:capability].any? { |m| m.include?("observable") })
  end

  test "energy_counter observable requires a counter block" do
    cap = valid_capability.merge("observable" => "energy_counter")
    channel = Resources::Channel.new(resource_id: "reg:channel/c", instrument: @instrument, capability: cap)
    assert_not channel.valid?
    assert(channel.errors[:capability].any? { |m| m.include?("counter") })
  end

  test "a malformed resource_id is rejected" do
    channel = Resources::Channel.new(resource_id: "otii-main", instrument: @instrument, capability: valid_capability)
    assert_not channel.valid?
  end

  test "commissioning follows the state machine and rejects illegal jumps" do
    channel = build_channel
    channel.transition_to!(:commissioning)
    channel.transition_to!(:available)
    assert channel.available?
    assert channel.reservable?

    assert_raises(ActiveRecord::RecordInvalid) { build_channel(resource_id: "reg:channel/x").transition_to!(:available) }
  end

  test "updating the capability retains the prior version for historical interpretation" do
    channel = build_channel
    original = channel.capability
    revised = valid_capability.merge("boundary" => "ac_wall")

    assert_difference -> { AuditEvent.where(action: "channel:recapability").count }, 1 do
      channel.update_capability!(revised)
    end

    assert_equal 2, channel.version
    assert_equal "ac_wall", channel.reload.capability["boundary"]
    assert_equal original, channel.capability_at(1)
    assert_equal revised, channel.capability_at(2)
  end
end
