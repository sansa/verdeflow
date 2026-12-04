# Measurement sources a device agent can detect on its host, and how each is
# commissioned as an instrument + channel when a lab operator adds it. Each
# capability matches what the collector's source declares for its stream
# (apps/collector sources.py), which the control plane checks on upload.
module Resources::SourceCatalog
  CLOCK = { "source" => "host_utc", "alignable" => true }.freeze

  def self.power(id) = [ { "id" => id, "quantity" => "power", "unit" => "W" } ]
  def self.energy(id) = [ { "id" => id, "quantity" => "energy", "unit" => "J" } ]

  SOURCES = {
    "pi5_pmic" => {
      model: "Raspberry Pi 5 PMIC",
      capability: { "measurement_class" => "hardware_measured", "observable" => "power", "boundary" => "dc_rail",
                    "clock" => CLOCK, "channels" => power("pmic-total") }
    },
    "powerjoular" => {
      model: "PowerJoular",
      capability: { "measurement_class" => "software_estimated", "observable" => "power", "boundary" => "other",
                    "boundary_detail" => "PowerJoular CPU power model (on a Raspberry Pi: from CPU utilization)",
                    "clock" => CLOCK, "channels" => power("powerjoular-total") }
    },
    "codecarbon" => {
      model: "CodeCarbon",
      capability: { "measurement_class" => "software_estimated", "observable" => "energy_counter", "boundary" => "other",
                    "boundary_detail" => "CodeCarbon host energy model", "clock" => CLOCK,
                    "channels" => energy("codecarbon-host"), "counter" => { "reset_tolerance" => 0 } }
    },
    "rapl" => {
      model: "Intel RAPL package",
      capability: { "measurement_class" => "software_estimated", "observable" => "energy_counter",
                    "boundary" => "component_rapl", "clock" => CLOCK, "channels" => energy("rapl-package"),
                    "counter" => { "reset_tolerance" => 0 } }
    },
    "utilization_tdp" => {
      model: "CPU utilization x TDP estimate",
      capability: { "measurement_class" => "software_estimated", "observable" => "power",
                    "boundary" => "process_estimate", "clock" => CLOCK, "channels" => power("cpu-estimate") }
    }
  }.freeze

  def self.kinds = SOURCES.keys

  def self.slug_for(host, kind) = "#{host.resource_id.delete_prefix('reg:host/')}-#{kind.tr('_', '-')}"

  # An instrument created from a detected source (rather than added by hand).
  def self.auto?(instrument)
    kinds.include?(instrument.driver) &&
      instrument.resource_id == "reg:instrument/#{slug_for(instrument.host, instrument.driver)}"
  end

  # Keeps a host's automatic instruments in step with what its agent detected:
  # a detected source is added (or brought back from maintenance), and one that
  # is no longer detected goes to maintenance so manifests cannot pick it. A
  # channel a lab operator quarantined or retired is left alone.
  def self.sync!(host)
    return if host.state == "retired"

    host.detected_sources.each do |source|
      kind = source["kind"]
      next unless kinds.include?(kind)

      channel = Resources::Channel.find_by(resource_id: "reg:channel/#{slug_for(host, kind)}")
      if source["available"]
        if channel.nil? then commission!(host, kind)
        elsif channel.state == "maintenance" then channel.transition_to!(:available)
        end
      elsif channel&.state == "available"
        channel.transition_to!(:maintenance)
      end
    end
  end

  # Commissions a detected source on a host as reg:instrument/<host>-<kind> with
  # one available channel reg:channel/<host>-<kind>, or returns the existing one.
  def self.commission!(host, kind)
    entry = SOURCES.fetch(kind)
    slug = slug_for(host, kind)
    Resources::Record.transaction do
      instrument = Resources::Instrument.find_or_create_by!(resource_id: "reg:instrument/#{slug}") do |i|
        i.host = host
        i.model = entry[:model]
        i.driver = kind
        i.state = "available"
      end
      channel = instrument.channels.find_by(resource_id: "reg:channel/#{slug}") ||
        instrument.channels.create!(resource_id: "reg:channel/#{slug}", capability: entry[:capability])
      channel.transition_to!(:commissioning) if channel.state == "planned"
      channel.transition_to!(:available) if channel.state == "commissioning"
      channel
    end
  end
end
