// Summary statistics over a manifest's runs (its repetitions).
//
// Energy statistics use only runs whose latest result is `valid`: a partial or
// failed measurement covers less than the intended window (or nothing), so
// averaging it in would misstate the energy. Counts of every outcome are kept so
// the excluded runs stay visible.
import type { RequestLoad, RunSummary } from './api/types'

export interface ManifestStats {
  total: number
  finished: number
  inProgress: number
  withResult: number
  valid: number
  partial: number
  failed: number
  // over valid runs with an energy figure
  n: number
  meanJ: number | null
  sdJ: number | null // sample standard deviation; needs n >= 2
  cvPct: number | null // coefficient of variation, sd / mean
  minJ: number | null
  maxJ: number | null
  meanW: number | null // meanJ / window, when the manifest window is known
}

export function manifestStats(allRuns: RunSummary[], windowS?: number | null): ManifestStats {
  // Idle-baseline runs are a reference, not a measurement of the workload: they
  // are summarized separately (loadStats), never averaged in here.
  const runs = allRuns.filter((r) => r.condition !== 'baseline')
  const results = runs.map((r) => r.latest_result).filter((r) => r !== null)
  const energies = results
    .filter((r) => r.measurement_outcome === 'valid' && typeof r.gross_energy_j === 'number')
    .map((r) => r.gross_energy_j as number)

  const n = energies.length
  const meanJ = n > 0 ? energies.reduce((a, b) => a + b, 0) / n : null
  const sdJ = n >= 2 && meanJ !== null
    ? Math.sqrt(energies.reduce((acc, e) => acc + (e - meanJ) ** 2, 0) / (n - 1))
    : null

  return {
    total: runs.length,
    finished: runs.filter((r) => r.state === 'finished').length,
    inProgress: runs.filter((r) => r.state === 'pending' || r.state === 'active').length,
    withResult: results.length,
    valid: results.filter((r) => r.measurement_outcome === 'valid').length,
    partial: results.filter((r) => r.measurement_outcome === 'partial').length,
    failed: results.filter((r) => r.measurement_outcome === 'failed').length,
    n,
    meanJ,
    sdJ,
    cvPct: sdJ !== null && meanJ ? (sdJ / meanJ) * 100 : null,
    minJ: n > 0 ? Math.min(...energies) : null,
    maxJ: n > 0 ? Math.max(...energies) : null,
    meanW: meanJ !== null && windowS && windowS > 0 ? meanJ / windowS : null,
  }
}

function mean(xs: number[]): number | null {
  return xs.length ? xs.reduce((a, b) => a + b, 0) / xs.length : null
}

function sd(xs: number[]): number | null {
  const m = mean(xs)
  return xs.length >= 2 && m !== null ? Math.sqrt(xs.reduce((acc, x) => acc + (x - m) ** 2, 0) / (xs.length - 1)) : null
}

const nums = (xs: (number | null | undefined)[]) => xs.filter((x): x is number => typeof x === 'number')

export interface RequestStats {
  name: string
  method: string
  path: string
  requests: number
  errors: number
  p50: number | null // mean over runs of each run's p50
  p95: number | null
}

export interface LoadStats {
  loadRuns: number // loaded runs with a load summary
  baselineRuns: number
  meanRps: number | null
  p50: number | null // mean over runs of each run's latency percentile, ms
  p95: number | null
  p99: number | null
  requests: number
  errors: number
  errorRatePct: number | null
  loadedPowerW: number | null // mean power of valid loaded runs
  baselinePowerW: number | null // mean power of valid baseline runs
  netPowerW: number | null
  netMjPerRequest: number | null // mean over paired runs
  netMjPerRequestSd: number | null
  pairs: number // loaded runs with net figures
  perRequest: RequestStats[]
}

/**
 * Load-test figures over a manifest's runs (#26): throughput, latency, and
 * errors from each loaded run's load summary; power by condition; and net
 * energy per request from paired runs (each loaded run against its own idle
 * baseline, computed server-side). Latency percentiles are averaged per run,
 * not pooled, because each run reports its own distribution.
 */
export function loadStats(runs: RunSummary[]): LoadStats {
  const loaded = runs.filter((r) => r.condition !== 'baseline' && r.load?.kind === 'http_load')
  const httpLoads = loaded.map((r) => r.load).filter((l): l is Extract<NonNullable<RunSummary['load']>, { kind: 'http_load' }> => l?.kind === 'http_load')
  const validPower = (cond: 'load' | 'baseline') => nums(runs
    .filter((r) => (r.condition ?? 'load') === cond && r.latest_result?.measurement_outcome === 'valid')
    .map((r) => r.mean_power_w))
  const requests = httpLoads.reduce((a, l) => a + l.requests, 0)
  const errors = httpLoads.reduce((a, l) => a + l.http_errors + l.transport_errors, 0)
  const perRun = nums(loaded.map((r) => r.net_mj_per_request))
  const loadedPowerW = mean(validPower('load'))
  const baselinePowerW = mean(validPower('baseline'))

  const byName = new Map<string, { req: RequestLoad[] }>()
  for (const l of httpLoads) {
    for (const r of l.per_request ?? []) {
      const key = `${r.method} ${r.path} ${r.name}`
      byName.set(key, { req: [...(byName.get(key)?.req ?? []), r] })
    }
  }
  const perRequest = [...byName.values()].map(({ req }) => ({
    name: req[0].name, method: req[0].method, path: req[0].path,
    requests: req.reduce((a, r) => a + r.requests, 0),
    errors: req.reduce((a, r) => a + r.http_errors + r.transport_errors, 0),
    p50: mean(nums(req.map((r) => r.latency_ms.p50))),
    p95: mean(nums(req.map((r) => r.latency_ms.p95))),
  }))

  return {
    loadRuns: httpLoads.length,
    baselineRuns: runs.filter((r) => r.condition === 'baseline').length,
    meanRps: mean(httpLoads.map((l) => l.rps)),
    p50: mean(nums(httpLoads.map((l) => l.latency_ms.p50))),
    p95: mean(nums(httpLoads.map((l) => l.latency_ms.p95))),
    p99: mean(nums(httpLoads.map((l) => l.latency_ms.p99))),
    requests,
    errors,
    errorRatePct: requests > 0 ? (errors / requests) * 100 : null,
    loadedPowerW,
    baselinePowerW,
    netPowerW: mean(nums(loaded.map((r) => r.net_power_w))),
    netMjPerRequest: mean(perRun),
    netMjPerRequestSd: sd(perRun),
    pairs: perRun.length,
    perRequest,
  }
}
