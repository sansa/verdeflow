module Resources
  # Resolves manifest resource references to commissioned registry entries.
  # Uncommissioned or unknown references are refused, so a reservation can never
  # bind to a resource that is not available for measurement.
  class Registry
    class Uncommissioned < StandardError; end

    def self.resolve_channel!(resource_id)
      channel = Resources::Channel.find_by(resource_id: resource_id)
      raise Uncommissioned, "unknown channel #{resource_id}" if channel.nil?
      raise Uncommissioned, "channel #{resource_id} is #{channel.state}, not available" unless channel.available?

      channel
    end

    def self.commissioned_channel(resource_id)
      resolve_channel!(resource_id)
    rescue Uncommissioned
      nil
    end
  end
end
