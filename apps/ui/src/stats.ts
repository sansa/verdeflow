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
  const runs = allRuns.filter((r) => (r.condition ?? 'load') === 'load') // not baselines or prime runs
  const results = runs.map((r) => r.latest_result).filter((r) => r !== null)
  // Per-request profile runs each measure a different request: averaging their
  // energy together would mean nothing (requestEnergy ranks them instead).
  const energies = runs
    .filter((r) => typeof r.request_index !== 'number')
    .map((r) => r.latest_result)
    .filter((r) => r !== null && r.measurement_outcome === 'valid' && typeof r.gross_energy_j === 'number')
    .map((r) => r!.gross_energy_j as number)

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
  // Mix runs only: per-request profile runs are summarized by requestEnergy.
  // Valid runs only, like the energy figures, so a run that went wrong (e.g. a
  // cold service falling behind) does not skew throughput and latency.
  const loaded = runs.filter((r) => (r.condition ?? 'load') === 'load' && r.load?.kind === 'http_load' && typeof r.request_index !== 'number'
    && r.latest_result?.measurement_outcome === 'valid')
  const httpLoads = loaded.map((r) => r.load).filter((l): l is Extract<NonNullable<RunSummary['load']>, { kind: 'http_load' }> => l?.kind === 'http_load')
  const validPower = (cond: 'load' | 'baseline') => nums(runs
    .filter((r) => (r.condition ?? 'load') === cond && r.latest_result?.measurement_outcome === 'valid'
      && (cond === 'baseline' || typeof r.request_index !== 'number'))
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

// --- Inference -------------------------------------------------------------

/** log Γ(x) (Lanczos), for the incomplete beta function. */
function logGamma(x: number): number {
  const c = [76.1800917294715, -86.5053203294168, 24.0140982408309, -1.23173957245015, 0.00120865097386618, -0.000005395239384953]
  let y = x
  const t = x + 5.5 - (x + 0.5) * Math.log(x + 5.5)
  let ser = 1.00000000019001
  for (const k of c) ser += k / ++y
  return -t + Math.log((2.506628274631 * ser) / x)
}

/** Regularized incomplete beta I_x(a, b) (continued fraction, Numerical Recipes). */
function incompleteBeta(x: number, a: number, b: number): number {
  if (x <= 0) return 0
  if (x >= 1) return 1
  const front = Math.exp(logGamma(a + b) - logGamma(a) - logGamma(b) + a * Math.log(x) + b * Math.log(1 - x))
  const cf = (aa: number, bb: number, xx: number) => {
    let c = 1, d = 1 - ((aa + bb) * xx) / (aa + 1)
    d = 1 / (Math.abs(d) < 1e-30 ? 1e-30 : d)
    let h = d
    for (let m = 1; m <= 200; m++) {
      const m2 = 2 * m
      let num = (m * (bb - m) * xx) / ((aa + m2 - 1) * (aa + m2))
      d = 1 + num * d; d = 1 / (Math.abs(d) < 1e-30 ? 1e-30 : d)
      c = 1 + num / c; c = Math.abs(c) < 1e-30 ? 1e-30 : c
      h *= d * c
      num = (-(aa + m) * (aa + bb + m) * xx) / ((aa + m2) * (aa + m2 + 1))
      d = 1 + num * d; d = 1 / (Math.abs(d) < 1e-30 ? 1e-30 : d)
      c = 1 + num / c; c = Math.abs(c) < 1e-30 ? 1e-30 : c
      const del = d * c
      h *= del
      if (Math.abs(del - 1) < 1e-12) break
    }
    return h
  }
  return x < (a + 1) / (a + b + 2) ? (front * cf(a, b, x)) / a : 1 - (front * cf(b, a, 1 - x)) / b
}

/** Student t cumulative distribution P(T <= t) with df degrees of freedom. */
export function tCdf(t: number, df: number): number {
  const tail = 0.5 * incompleteBeta(df / (df + t * t), df / 2, 0.5)
  return t >= 0 ? 1 - tail : tail
}

/** The t value with P(T <= t) = p (bisection; p in (0.5, 1)). */
export function tQuantile(p: number, df: number): number {
  let lo = 0, hi = 1e4
  for (let i = 0; i < 200; i++) {
    const mid = (lo + hi) / 2
    if (tCdf(mid, df) < p) lo = mid; else hi = mid
  }
  return (lo + hi) / 2
}

export interface Summary { n: number; mean: number | null; sd: number | null; ci95: number | null }

/** n, mean, sample SD, and the 95% CI half-width of the mean. */
export function summarize(xs: number[]): Summary {
  const m = mean(xs)
  const s = sd(xs)
  return { n: xs.length, mean: m, sd: s, ci95: s !== null ? tQuantile(0.975, xs.length - 1) * (s / Math.sqrt(xs.length)) : null }
}

export interface Difference {
  diff: number // mean(b) - mean(a)
  pct: number | null // relative to mean(a)
  lo: number // 95% CI of the difference (Welch)
  hi: number
  df: number
  p: number // two-sided p-value (Welch's t-test)
}

/**
 * Welch's two-sample comparison of means (unequal variances): the difference
 * b − a with its 95% confidence interval and p-value. Needs n >= 2 per side.
 */
export function welch(a: number[], b: number[]): Difference | null {
  if (a.length < 2 || b.length < 2) return null
  const ma = mean(a)!, mb = mean(b)!
  const va = sd(a)! ** 2 / a.length, vb = sd(b)! ** 2 / b.length
  const se = Math.sqrt(va + vb)
  const diff = mb - ma
  if (se === 0) return { diff, pct: ma ? (diff / ma) * 100 : null, lo: diff, hi: diff, df: a.length + b.length - 2, p: diff === 0 ? 1 : 0 }
  const df = (va + vb) ** 2 / ((va ** 2) / (a.length - 1) + (vb ** 2) / (b.length - 1))
  const half = tQuantile(0.975, df) * se
  const p = 2 * (1 - tCdf(Math.abs(diff / se), df))
  return { diff, pct: ma ? (diff / ma) * 100 : null, lo: diff - half, hi: diff + half, df, p }
}

export interface RequestEnergy {
  index: number
  name: string
  method: string | null
  path: string | null
  energy: Summary // net mJ per request over the request's runs
  values: number[] // per-run net mJ per request
  // Per-run values of the other metrics, for significance tests in the ranking.
  perRun: { p50: number[]; p95: number[]; p99: number[]; rps: number[]; errorPct: number[]; latePct: number[] }
  rps: number | null
  p50: number | null
  p95: number | null
  p99: number | null
  errors: number
  requests: number
  late: number
}

/**
 * Energy per request type from a per-request profile (#26): each request runs
 * on its own against its repetition's idle baseline, so its net energy per
 * request is measured, not apportioned. Ranked most expensive first.
 */
export function requestEnergy(runs: RunSummary[]): RequestEnergy[] {
  const groups = new Map<number, RunSummary[]>()
  for (const r of runs) {
    if ((r.condition ?? 'load') === 'load' && typeof r.request_index === 'number' && r.latest_result?.measurement_outcome === 'valid') {
      groups.set(r.request_index, [...(groups.get(r.request_index) ?? []), r])
    }
  }
  return [...groups.entries()].map(([index, group]) => {
    const loads = group.map((r) => r.load).filter((l): l is Extract<NonNullable<RunSummary['load']>, { kind: 'http_load' }> => l?.kind === 'http_load')
    const values = nums(group.map((r) => r.net_mj_per_request))
    const one = loads[0]?.per_request?.[0]
    return {
      index,
      name: group[0].request_name ?? one?.name ?? `request ${index + 1}`,
      method: one?.method ?? null,
      path: one?.path ?? null,
      energy: summarize(values),
      values,
      perRun: {
        p50: nums(loads.map((l) => l.latency_ms.p50)),
        p95: nums(loads.map((l) => l.latency_ms.p95)),
        p99: nums(loads.map((l) => l.latency_ms.p99)),
        rps: loads.map((l) => l.rps),
        errorPct: loads.filter((l) => l.requests > 0).map((l) => ((l.http_errors + l.transport_errors) / l.requests) * 100),
        latePct: loads.filter((l) => l.requests > 0).map((l) => ((l.late ?? 0) / l.requests) * 100),
      },
      rps: mean(loads.map((l) => l.rps)),
      p50: mean(nums(loads.map((l) => l.latency_ms.p50))),
      p95: mean(nums(loads.map((l) => l.latency_ms.p95))),
      p99: mean(nums(loads.map((l) => l.latency_ms.p99))),
      errors: loads.reduce((a, l) => a + l.http_errors + l.transport_errors, 0),
      requests: loads.reduce((a, l) => a + l.requests, 0),
      late: loads.reduce((a, l) => a + (l.late ?? 0), 0),
    }
  }).sort((x, y) => (y.energy.mean ?? -Infinity) - (x.energy.mean ?? -Infinity))
}

/** The median, or null for an empty list. */
export function median(xs: number[]): number | null {
  if (xs.length === 0) return null
  const s = [...xs].sort((a, b) => a - b)
  const mid = Math.floor(s.length / 2)
  return s.length % 2 ? s[mid] : (s[mid - 1] + s[mid]) / 2
}

/**
 * Indices of outlier runs: more than `k` robust standard deviations from the
 * median, where the robust SD is 1.4826 × the median absolute deviation (MAD).
 * Unlike mean ± SD, this is not pulled by the outlier itself, so it works at
 * small n. With fewer than 4 runs, or MAD = 0, nothing is flagged.
 */
export function outlierIndices(xs: number[], k = 3): number[] {
  if (xs.length < 4) return []
  const m = median(xs)!
  const mad = median(xs.map((x) => Math.abs(x - m)))!
  if (mad === 0) return []
  const scale = 1.4826 * mad
  return xs.flatMap((x, i) => (Math.abs(x - m) > k * scale ? [i] : []))
}
