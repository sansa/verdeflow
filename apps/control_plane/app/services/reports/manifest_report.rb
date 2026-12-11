module Reports
  # A VerdeFlow-branded PDF for one manifest: setup, results (with the request
  # ranking chart and table for a per-request profile), every run, and notes.
  class ManifestReport < Base
    include ManifestSections

    def initialize(manifest, filter: {})
      @manifest = manifest
      super(kind: "Manifest report", title: "#{manifest.plan.title} · Manifest ##{manifest.revision}", filter: filter)
    end

    def render
      write_manifest(@manifest, standalone: true)
      super
    end

    def filename
      "#{@manifest.plan.title.parameterize}-manifest-#{@manifest.revision}.pdf"
    end
  end
end
