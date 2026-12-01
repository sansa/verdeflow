// Manifest templates: the software estimators the measure CLI implements, and a
// coordinated HTTP load test (#26).

export type EstimatorKey = 'simulated' | 'utilization_tdp' | 'rapl' | 'codecarbon'

// Software estimators the measure CLI implements. CodeCarbon is a heavy optional
// dependency on the measuring host; if it is not installed the run fails cleanly.
export const ESTIMATORS: { key: EstimatorKey; label: string; hint: string }[] = [
  { key: 'utilization_tdp', label: 'CPU utilization × TDP', hint: 'Estimates power from process CPU load and a declared package TDP. Runs on any host.' },
  { key: 'rapl', label: 'Intel RAPL counter', hint: 'Reads the Intel RAPL energy_uj counter. Linux on Intel only.' },
  { key: 'codecarbon', label: 'CodeCarbon (host energy)', hint: 'CodeCarbon host energy model (CPU+RAM+GPU). Requires the codecarbon package on the measuring host.' },
  { key: 'simulated', label: 'Simulated', hint: 'Synthetic constant-power trace. For wiring and demos — not a real measurement.' },
]

export function buildManifest(source: EstimatorKey, windowS: number, tdpW: number, workers: number): string {
  // Each instrument names its plugin schema version; the server validates the
  // config against it (#105).
  const instrument: Record<string, unknown> =
    source === 'utilization_tdp' ? { kind: 'utilization_tdp', schema_version: '1.0.0', config: { tdp_w: tdpW, workers } }
    : source === 'rapl' ? { kind: 'rapl', schema_version: '1.1.0', config: { zone_path: '/sys/class/powercap/intel-rapl:0' } }
    : source === 'codecarbon' ? { kind: 'codecarbon', schema_version: '1.0.0', config: { country_iso_code: 'USA' } }
    : { kind: 'simulated', schema_version: '1.0.0', config: { power_w: 12 } }
  return JSON.stringify({
    schema_version: '0.1.0',
    method: { measurement_window_s: windowS },
    measurement: { instruments: [instrument] },
  }, null, 2)
}

export const STARTER_CONTENT = buildManifest('utilization_tdp', 5, 28, 2)

export interface HttpLoadTemplate {
  targetUrl: string
  concurrency: number
  warmupS: number
  windowS: number
  repetitions: number
  baseline: boolean
  channel: string // a commissioned channel, e.g. reg:channel/package-0
  collectorHost: string // the channel's host
  instrumentKind: string // the channel's instrument kind, e.g. rapl
  target: string // registry id for the system under test
  loadGenerator: string // registry id for the load generator host
}

/**
 * A coordinated HTTP load test: the load generator sends `requests` (edit the
 * mix in the JSON: method, path, body, headers, weight) for the window after a
 * warm-up; with a baseline each repetition is paired with an idle run.
 */
export function buildHttpLoadManifest(t: HttpLoadTemplate): string {
  const instrumentConfig = t.instrumentKind === 'rapl' ? { zone_path: '/sys/class/powercap/intel-rapl:0' } : {}
  return JSON.stringify({
    schema_version: '0.1.0',
    repetitions: t.repetitions,
    ordering: { randomize: true, seed: 42 },
    method: { warmup_s: t.warmupS, measurement_window_s: t.windowS, cooldown_s: 5, baseline: t.baseline ? 'idle' : 'none' },
    workload: {
      kind: 'http_load', schema_version: '1.1.0',
      config: {
        target_url: t.targetUrl, concurrency: t.concurrency, timeout_s: 10,
        requests: [
          { name: 'list items', method: 'GET', path: 'api/items', weight: 3 },
          { name: 'create item', method: 'POST', path: 'api/items', weight: 1, body: { name: 'load test' } },
        ],
      },
    },
    measurement: { instruments: [{ kind: t.instrumentKind, schema_version: t.instrumentKind === 'rapl' ? '1.1.0' : '1.0.0', resource_id: t.channel, config: instrumentConfig }] },
    resources: { collector_host: t.collectorHost, target: t.target, load_generator: t.loadGenerator },
  }, null, 2)
}
