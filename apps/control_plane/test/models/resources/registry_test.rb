require "test_helper"

class Resources::RegistryTest < ActiveSupport::TestCase
  def capability
    {
      "measurement_class" => "hardware_measured",
      "observable" => "power",
      "boundary" => "ac_wall",
      "clock" => { "source" => "ntp_disciplined", "alignable" => true },
      "channels" => [ { "id" => "ch_p", "quantity" => "power", "unit" => "W" } ]
    }
  end

  setup do
    host = Resources::Host.create!(resource_id: "reg:host/frontend-01", role: "target")
    instrument = Resources::Instrument.create!(resource_id: "reg:instrument/ac-01", host: host, model: "AC analyzer")
    @channel = Resources::Channel.create!(resource_id: "reg:channel/ac-01-main", instrument: instrument, capability: capability)
  end

  test "an uncommissioned channel cannot be resolved for measurement" do
    error = assert_raises(Resources::Registry::Uncommissioned) do
      Resources::Registry.resolve_channel!("reg:channel/ac-01-main")
    end
    assert_includes error.message, "not available"
    assert_nil Resources::Registry.commissioned_channel("reg:channel/ac-01-main")
  end

  test "an unknown channel reference is refused" do
    assert_raises(Resources::Registry::Uncommissioned) do
      Resources::Registry.resolve_channel!("reg:channel/does-not-exist")
    end
  end

  test "a commissioned channel resolves" do
    @channel.transition_to!(:commissioning)
    @channel.transition_to!(:available)
    assert_equal @channel, Resources::Registry.resolve_channel!("reg:channel/ac-01-main")
    assert_equal @channel, Resources::Registry.commissioned_channel("reg:channel/ac-01-main")
  end
end
