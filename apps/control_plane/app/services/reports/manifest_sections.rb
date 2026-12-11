module Reports
  # How one manifest is written into a report: its setup (workload, requests,
  # instrument, software under test, machine), its results (run counts, idle
  # baseline, the request ranking or the energy summary), every run, and notes.
  # Shared by the manifest report and the plan report.
  module ManifestSections
    def write_manifest(manifest, standalone:)
      plan = manifest.plan
      content = manifest.content || {}
      if standalone
        title("#{plan.title} · Manifest ##{manifest.revision}",
          [ "Project #{plan.project.name}", manifest.state.capitalize,
            (manifest.accepted_at && "accepted #{when_utc(manifest.accepted_at)}"), "content sha256 #{short(manifest.content_sha256)}" ].compact.join(" · "))
        filter_note
      else
        pdf.start_new_page
        title("Manifest ##{manifest.revision}", "#{manifest.state.capitalize} · content sha256 #{short(manifest.content_sha256)}")
      end
      runs = filtered_runs(manifest.runs).includes(:attempts, :series, :manifest).order(:series_id, :series_position, :repetition_index).to_a
      metrics = RunMetrics.for(runs)
      write_setup(manifest, content)
      write_results(manifest, content, runs, metrics)
      write_runs(runs, metrics)
      write_notes(content, runs)
    end

    private
      def write_setup(manifest, content)
        section "Setup"
        method = content["method"] || {}
        workload = content["workload"] || {}
        config = workload["config"] || {}
        http = workload["kind"] == "http_load"
        facts([
          [ "Workload", http ? "HTTP load test" : (workload["kind"] || "measurement only") ],
          [ "Load", http && (config["rate_rps"] ? "fixed #{config['rate_rps']} req/s, up to #{config['concurrency']} in flight" : "closed loop, #{config['concurrency']} workers") ],
          [ "Measures", http && (method["profile"] == "per_request" ? "each request separately (against an idle baseline)" : "the whole request mix") ],
          [ "Target URL", config["target_url"] ],
          [ "Timing", [ ("warm-up #{method['warmup_s']} s" if method["warmup_s"]), ("measured window #{method['measurement_window_s']} s" if method["measurement_window_s"]),
                        ("cooldown #{method['cooldown_s']} s" if method["cooldown_s"]), ("series warm-up #{method['series_warmup_s']} s" if method["series_warmup_s"]) ].compact.join(", ") ],
          [ "Repetitions", [ content["repetitions"] || 1, (method["baseline"] == "idle" ? "an idle baseline per repetition" : nil),
                             (content.dig("ordering", "randomize") ? "order shuffled (seed #{content.dig('ordering', 'seed')})" : nil) ].compact.join(" · ") ]
        ])
        requests = Array(config["requests"])
        if requests.any?
          subheading "Requests"
          grid([ "#", "Name", "Method", "Path", "Weight" ],
            requests.each_with_index.map { |r, i| [ i + 1, r["name"].to_s, r["method"] || "GET", r["path"].to_s, r["weight"] || 1 ] },
            widths: { 0 => 18, 1 => 120, 2 => 50, 4 => 50 }, align: { 0 => :right, 4 => :right }, mono: [ 3 ])
        end

        instrument = Array(content.dig("measurement", "instruments")).first || {}
        channel = Resources::Channel.find_by(resource_id: instrument["resource_id"])
        cap = channel&.capability || {}
        subheading "Measurement"
        facts([
          [ "Instrument", [ Base::INSTRUMENTS[instrument["kind"]] || instrument["kind"], (instrument["schema_version"] && "v#{instrument['schema_version']}") ].compact.join(" ") ],
          [ "Channel", instrument["resource_id"] ],
          [ "Measures", [ cap["measurement_class"], cap["observable"], cap["boundary"] ].compact.map { |v| v.tr("_", " ") }.join(" · ").presence ],
          [ "Sample rate", instrument.dig("config", "sample_rate_hz") && "#{instrument.dig('config', 'sample_rate_hz')} Hz" ]
        ])

        target = content["target"]
        if target.is_a?(Hash) && target["repository"].present?
          subheading "Software under test"
          facts([
            [ "Image", "#{target['repository']}:#{target['tag']}" ],
            [ "Digest", target["image_ref"] ],
            [ "Ports", Array(target["ports"]).join(", ") ],
            [ "Ready when", target["readiness"] && (target.dig("readiness", "kind") == "http" ? "HTTP #{target.dig('readiness', 'path')} answers" : "port #{target.dig('readiness', 'port')} opens") ],
            [ "Dependencies", Array(target["dependencies"]).map { |d|
              "#{d['name']}: #{d['repository']}:#{d['tag']} @ #{short(d['image_ref'])}#{d['added_latency_ms'].to_f.positive? ? " (+#{d['added_latency_ms']} ms latency)" : ''}" }.join("\n") ]
          ])
        end

        hosts = [ content.dig("resources", "target"), content.dig("resources", "collector_host") ].compact.uniq
        Resources::Host.where(resource_id: hosts).find_each do |host|
          inv = host.inventory || {}
          next if inv.empty?

          cpu = inv["cpu"] || {}
          subheading "Machine #{host.resource_id.delete_prefix('reg:host/')}"
          facts([
            [ "Board", [ inv.dig("board", "model"), (inv.dig("board", "revision") && "rev #{inv.dig('board', 'revision')}") ].compact.join(" · ") ],
            [ "CPU", [ cpu["model"], (cpu["logical_cores"] && "#{cpu['logical_cores']} cores"),
                       (cpu["min_mhz"] && cpu["max_mhz"] && "#{cpu['min_mhz'].round}–#{cpu['max_mhz'].round} MHz"),
                       (cpu["scaling_max_mhz"] && cpu["max_mhz"] && cpu["scaling_max_mhz"] < cpu["max_mhz"] ? "capped at #{cpu['scaling_max_mhz'].round} MHz" : nil),
                       (cpu["governor"] && "#{cpu['governor']} governor") ].compact.join(" · ") ],
            [ "Memory", inv.dig("memory", "total_bytes") && format("%.1f GB", inv.dig("memory", "total_bytes") / 1024.0**3) ],
            [ "OS", [ inv.dig("os", "pretty_name"), inv.dig("os", "kernel"), inv["arch"] ].compact.join(" · ") ],
            [ "Storage", inv["storage"].is_a?(Hash) && [ { "nvme" => "NVMe", "sd_or_emmc" => "SD card or eMMC", "usb_or_sata" => "USB or SATA disk" }[inv.dig("storage", "kind")] || inv.dig("storage", "kind"),
                                                         inv.dig("storage", "model"), inv.dig("storage", "root_device") ].compact.join(" · ") ],
            [ "Firmware", [ inv.dig("firmware", "version").to_s.split("|").map(&:strip).reject { |s| s.empty? || s.start_with?("Copyright") }.join(" · ").presence,
                            inv.dig("firmware", "throttled") ].compact.join(" · ") ],
            [ "Agent", inv["agent_version"] && "vf-agent #{inv['agent_version']}" ],
            [ "Reported", "#{when_utc(host.inventory_at)} (the machine's details as last reported, not per run)" ]
          ])
        end
      end

      def write_results(manifest, content, runs, metrics)
        section "Results"
        results = Experiments::Result.where(run_id: runs.map(&:id)).order(:created_at).index_by(&:run_id)
        by_condition = runs.group_by { |r| r.condition.presence || "load" }
        outcome_counts = runs.filter_map { |r| results[r.id]&.measurement_outcome }.tally
        baselines = (by_condition["baseline"] || []).filter_map { |r| results[r.id]&.measurement_outcome == "valid" ? metrics[r.id][:mean_power_w] : nil }
        facts([
          [ "Runs", "#{runs.size} (#{by_condition.map { |c, rs| "#{rs.size} #{c}" }.join(', ')})" ],
          [ "Outcomes", outcome_counts.map { |o, n| "#{n} #{o}" }.join(", ").presence || "no results yet" ],
          [ "Idle baseline", baselines.any? && "#{watts(RankingStats.mean(baselines))}#{baselines.size > 1 ? format(' ± %.3f W (SD)', RankingStats.sd(baselines)) : ''}, n=#{baselines.size}" ]
        ])

        ranking = content.dig("method", "profile") == "per_request" ? RequestRanking.new(manifest, runs).rows : []
        if ranking.any?
          subheading "Net energy per request (mean with 95% CI, worst first)"
          ranking_chart(ranking)
          ranking_table(ranking)
          note("Net energy per request = (loaded − idle-baseline mean power) × measured window ÷ requests, for each loaded run paired " \
               "with its repetition's idle baseline. Worst and Best are marked only when that request's mean differs from every other's " \
               "with a 95% confidence interval (Welch) that excludes zero; otherwise the order is not conclusive. Outlier runs are more " \
               "than 3 robust standard deviations (1.4826 × MAD) from the request's median.")
        else
          energies = runs.filter_map { |r| results[r.id] if (r.condition.presence || "load") == "load" && results[r.id]&.measurement_outcome == "valid" }
            .filter_map { |res| res.gross_energy_j&.to_f }
          s = RankingStats.summarize(energies)
          facts([ [ "Gross energy", energies.any? && format("%.2f J mean%s over %d valid loaded run%s", s[:mean], s[:sd] ? format(" ± %.2f J (SD)", s[:sd]) : "", s[:n], s[:n] == 1 ? "" : "s") ] ])
        end
      end

      def write_runs(runs, metrics)
        section "Runs"
        results = Experiments::Result.where(run_id: runs.map(&:id)).order(:created_at).index_by(&:run_id)
        grid([ "#", "Series", "Condition", "Request", "Started (UTC)", "Outcome", "Power", "Net / request", "Req/s", "p95" ],
          runs.map do |r|
            m = metrics[r.id] || {}
            load = m[:load].is_a?(Hash) ? m[:load] : {}
            [ r.series_position || r.repetition_index, [ r.series&.name, (r.series&.label && "(#{r.series.label})") ].compact.join(" ").presence || "—",
              r.condition.presence || "load", m[:request_name] || "—",
              r.created_at.utc.strftime("%m-%d %H:%M"), results[r.id]&.measurement_outcome || "—", watts(m[:mean_power_w]),
              mj(m[:net_mj_per_request]), load["rps"] ? load["rps"].to_f.round(1) : "—", ms(load.dig("latency_ms", "p95")) ]
          end,
          widths: { 0 => 22, 1 => 64 }, align: { 0 => :right, 6 => :right, 7 => :right, 8 => :right, 9 => :right })
      end

      def write_notes(content, runs)
        classes = Experiments::Result.where(run_id: runs.map(&:id)).distinct.pluck(:measurement_class)
        kind = Array(content.dig("measurement", "instruments")).first&.dig("kind")
        notes = []
        notes << "The Raspberry Pi 5 PMIC reads the board's regulated DC rails (sum of V × A); it is uncalibrated and excludes the 5 V input conversion. Compare designs relatively, not as absolute joules." if kind == "pi5_pmic"
        notes << "Software-estimated results are not commissioned physical measurements." if classes.include?("software_estimated")
        notes << "Partial and failed results are listed but not averaged into the statistics; warm-up (prime) runs are excluded."
        section "Notes"
        notes.each { |n| note(n) }
      end
  end
end
