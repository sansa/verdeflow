# Validates a manifest document against the schema contract before it is stored
# or accepted (#105), in two layers:
#
# 1. The document against schemas/v0.1/manifest.schema.json ("spine light" for
#    v0.1): unknown top-level fields are rejected, and every field present is
#    validated (method, measurement, resources, ...).
# 2. Every instrument and workload block must name a registered plugin
#    (slot, kind, schema_version) and its `config` must pass that plugin's own
#    schema (schemas/v0.1/plugins). Unknown kinds or versions are rejected.
#
# Identity fields in the document (plan_id, revision), when present, must match
# the manifest record they belong to. Cross-field rules JSON Schema cannot say
# (#26): an http_load 1.1.0 workload is a coordinated run, so it needs a target,
# a load generator, and a window; an idle baseline needs a load generator. Errors are [{path, message}] with JSON
# pointers into the document.
require "json_schemer"

class ManifestValidator
  class SchemasMissing < StandardError; end

  Error = Struct.new(:path, :message) do
    def to_h = { path: path, message: message }
  end

  def self.schemas_dir
    ENV.fetch("VERDEFLOW_SCHEMAS_DIR") { File.join(MeasureRunner.repo_root, "schemas", "v0.1") }
  end

  # The loaded contract, cached per process: {manifest: schemer, plugins: {[slot, kind, version] => schemer}}.
  def self.contract
    @contract ||= load_contract
  end

  def self.reset!
    @contract = nil
  end

  def self.load_contract
    dir = schemas_dir
    raise SchemasMissing, "schema directory #{dir} not found (set VERDEFLOW_SCHEMAS_DIR)" unless File.directory?(dir)

    documents = (Dir[File.join(dir, "*.schema.json")] + Dir[File.join(dir, "plugins", "*.schema.json")])
      .map { |path| JSON.parse(File.read(path)) }
    by_id = documents.index_by { |doc| doc["$id"] }
    resolver = ->(uri) { by_id[uri.to_s.sub(/#.*\z/, "")] }
    schemer = ->(doc) { JSONSchemer.schema(doc, ref_resolver: resolver) }

    manifest = by_id["https://verdeflow.org/schemas/v0.1/manifest.schema.json"]
    raise SchemasMissing, "manifest.schema.json not found in #{dir}" unless manifest

    plugins = documents.filter_map do |doc|
      plugin = doc["x-plugin"]
      [ [ plugin["slot"], plugin["kind"], plugin["schema_version"] ], schemer.call(doc) ] if plugin
    end.to_h
    { manifest: schemer.call(manifest), plugins: plugins }
  end

  def self.validate(content, plan_public_id: nil, revision: nil)
    new(content).validate(plan_public_id: plan_public_id, revision: revision)
  end

  def initialize(content)
    @content = content
  end

  def validate(plan_public_id: nil, revision: nil)
    return [ Error.new("", "the manifest must be a JSON object").to_h ] unless @content.is_a?(Hash)

    errors = schema_errors(self.class.contract[:manifest], @content, "")
    errors += plugin_errors
    errors += semantic_errors
    errors += identity_errors(plan_public_id, revision)
    errors.uniq.map(&:to_h)
  end

  private
    def schema_errors(schemer, data, prefix)
      schemer.validate(data).map do |error|
        Error.new("#{prefix}#{error['data_pointer']}", error["error"])
      end
    end

    def plugin_errors
      blocks = []
      blocks << [ "workload", "/workload", @content["workload"] ] if @content["workload"].is_a?(Hash)
      Array(@content.dig("measurement", "instruments")).each_with_index do |instrument, index|
        blocks << [ "instrument", "/measurement/instruments/#{index}", instrument ] if instrument.is_a?(Hash)
      end
      blocks.flat_map do |slot, path, block|
        key = [ slot, block["kind"], block["schema_version"] ]
        next [] if block["kind"].blank? || block["schema_version"].blank? # layer 1 reports the missing field
        schemer = self.class.contract[:plugins][key]
        if schemer.nil?
          known = self.class.contract[:plugins].keys.select { |s, k, _| s == slot && k == block["kind"] }.map(&:last)
          detail = known.any? ? "known versions: #{known.sort.join(', ')}" : "unknown #{slot} kind"
          next [ Error.new(path, "#{slot} #{block['kind']}@#{block['schema_version']} is not registered (#{detail})") ]
        end
        schema_errors(schemer, block["config"] || {}, "#{path}/config")
      end
    end

    def semantic_errors
      errors = []
      resources = @content["resources"].is_a?(Hash) ? @content["resources"] : {}
      method = @content["method"].is_a?(Hash) ? @content["method"] : {}
      workload = @content["workload"]
      http_load = workload.is_a?(Hash) && workload["kind"] == "http_load" && %w[1.1.0 1.2.0].include?(workload["schema_version"])
      if http_load
        %w[target load_generator].each do |role|
          errors << Error.new("/resources/#{role}", "an http_load workload needs resources.#{role}") if resources[role].blank?
        end
        unless method["measurement_window_s"]
          errors << Error.new("/method/measurement_window_s", "an http_load workload needs a measurement window (the load period)")
        end
      end
      if method["profile"] == "per_request" && !http_load
        errors << Error.new("/method/profile", "a per-request profile needs an http_load 1.1.0+ workload")
      end
      if method["baseline"] == "idle" && resources["load_generator"].blank?
        errors << Error.new("/method/baseline", "an idle baseline needs a load generator (resources.load_generator)")
      end
      errors
    end

    def identity_errors(plan_public_id, revision)
      errors = []
      if plan_public_id && @content.key?("plan_id") && @content["plan_id"] != plan_public_id
        errors << Error.new("/plan_id", "does not match the plan this manifest belongs to")
      end
      if revision && @content.key?("revision") && @content["revision"] != revision
        errors << Error.new("/revision", "does not match this manifest's revision (#{revision})")
      end
      errors
    end
end
