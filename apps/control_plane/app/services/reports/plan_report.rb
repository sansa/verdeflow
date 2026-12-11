module Reports
  # A VerdeFlow-branded PDF for a plan: an overview of its manifests, then each
  # manifest that has runs, written as in its own manifest report.
  class PlanReport < Base
    include ManifestSections

    def initialize(plan, filter: {})
      @plan = plan
      super(kind: "Plan report", title: plan.title, filter: filter)
    end

    def render
      manifests = @plan.manifests.order(:revision).to_a
      owner = User.find_by(id: @plan.created_by_id)
      title(@plan.title, [ "Project #{@plan.project.name}", (owner && "owned by #{owner.email_address}"), "created #{when_utc(@plan.created_at)}",
                           "#{manifests.size} manifest#{'s' unless manifests.size == 1}" ].compact.join(" · "))
      filter_note
      section "Manifests"
      grid([ "Manifest", "State", "Workload", "Instrument", "Runs", "Valid", "Headline" ],
        manifests.map { |m| overview_row(m) }, widths: { 0 => 50, 1 => 54, 2 => 100, 3 => 84, 4 => 38, 5 => 36 },
        align: { 4 => :right, 5 => :right })
      manifests.select { |m| filtered_runs(m.runs).exists? }.each { |m| write_manifest(m, standalone: false) }
      super
    end

    def filename
      "#{@plan.title.parameterize}-plan-report.pdf"
    end

    private
      def overview_row(manifest)
        content = manifest.content || {}
        config = content.dig("workload", "config") || {}
        runs = filtered_runs(manifest.runs).to_a
        valid = Experiments::Result.where(run_id: runs.map(&:id), measurement_outcome: "valid").distinct.count(:run_id)
        instrument = Array(content.dig("measurement", "instruments")).first&.dig("kind")
        workload = if content.dig("workload", "kind") == "http_load"
          [ (config["rate_rps"] ? "#{config['rate_rps']} req/s" : "closed loop"), "#{content['repetitions'] || 1} rep",
            (content.dig("method", "profile") == "per_request" ? "per request" : "mix") ].join(" · ")
        else
          content.dig("workload", "kind") || "—"
        end
        [ "##{manifest.revision}", manifest.state, workload, INSTRUMENTS[instrument] || instrument || "—", runs.size, valid, headline(manifest, content) ]
      end

      def headline(manifest, content)
        runs = filtered_runs(manifest.runs).includes(:attempts, :series, :manifest).to_a
        return "—" if runs.empty?
        return "—" unless content.dig("method", "profile") == "per_request"

        rows = RequestRanking.for(manifest, runs: runs).select { |r| r.energy[:mean] }
        return "—" if rows.empty?

        "highest #{rows.first.name} #{mj(rows.first.energy[:mean])}; lowest #{rows.last.name} #{mj(rows.last.energy[:mean])}"
      end
  end
end
