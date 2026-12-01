// Manifest templates for the software estimators the measure CLI implements.
// The coordinated HTTP load test has its own form (loadTest.ts, LoadTestForm).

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
