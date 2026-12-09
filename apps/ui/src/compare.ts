// A/B comparison of two manifests' runs (#26): per-run values for each metric,
// compared with Welch's t-test (the difference B − A and its 95% CI).
import type { RunSummary } from './api/types'
import { requestEnergy, summarize, welch, type Difference, type Summary } from './stats'

type HttpLoad = Extract<NonNullable<RunSummary['load']>, { kind: 'http_load' }>

export interface MetricDef {
  key: string
  label: string
  unit: string
  digits: number
  better: 'lower' | 'higher'
  values: (runs: RunSummary[]) => number[] // one value per run
}

// Every metric uses the same runs: loaded mix runs with a valid result. A
// partial or failed run (e.g. a cold service that fell behind) would otherwise
// skew throughput and latency while being excluded from energy.
const loadedMix = (runs: RunSummary[]) => runs.filter((r) => (r.condition ?? 'load') === 'load' && typeof r.request_index !== 'number'
  && r.latest_result?.measurement_outcome === 'valid')
const validLoaded = loadedMix
const httpLoad = (r: RunSummary): HttpLoad | null => (r.load?.kind === 'http_load' ? r.load : null)
const finite = (xs: (number | null | undefined)[]) => xs.filter((x): x is number => typeof x === 'number' && Number.isFinite(x))

export const METRICS: MetricDef[] = [
  { key: 'net_mj', label: 'Net energy / request', unit: 'mJ', digits: 3, better: 'lower',
    values: (runs) => finite(loadedMix(runs).map((r) => r.net_mj_per_request)) },
  { key: 'net_w', label: 'Net power', unit: 'W', digits: 2, better: 'lower',
    values: (runs) => finite(loadedMix(runs).map((r) => r.net_power_w)) },
  { key: 'power', label: 'Loaded power', unit: 'W', digits: 2, better: 'lower',
    values: (runs) => finite(validLoaded(runs).map((r) => r.mean_power_w)) },
  { key: 'rps', label: 'Throughput', unit: 'req/s', digits: 0, better: 'higher',
    values: (runs) => finite(loadedMix(runs).map((r) => httpLoad(r)?.rps)) },
  { key: 'p50', label: 'Latency p50', unit: 'ms', digits: 2, better: 'lower',
    values: (runs) => finite(loadedMix(runs).map((r) => httpLoad(r)?.latency_ms.p50)) },
  { key: 'p95', label: 'Latency p95', unit: 'ms', digits: 2, better: 'lower',
    values: (runs) => finite(loadedMix(runs).map((r) => httpLoad(r)?.latency_ms.p95)) },
  { key: 'errors', label: 'Error rate', unit: '%', digits: 3, better: 'lower',
    values: (runs) => finite(loadedMix(runs).map((r) => {
      const l = httpLoad(r)
      return l && l.requests > 0 ? ((l.http_errors + l.transport_errors) / l.requests) * 100 : null
    })) },
]

export type Verdict = 'better' | 'worse' | 'no_difference' | 'insufficient'

export interface MetricComparison {
  metric: MetricDef
  a: Summary
  b: Summary
  diff: Difference | null
  verdict: Verdict
}

/** Better / worse when the 95% CI of B − A excludes zero, in the metric's good direction. */
export function verdictOf(diff: Difference | null, better: 'lower' | 'higher'): Verdict {
  if (!diff) return 'insufficient'
  if (diff.lo <= 0 && diff.hi >= 0) return 'no_difference'
  const lower = diff.hi < 0
  return (better === 'lower') === lower ? 'better' : 'worse'
}

export function compareMetric(metric: MetricDef, a: RunSummary[], b: RunSummary[]): MetricComparison {
  const va = metric.values(a)
  const vb = metric.values(b)
  const diff = welch(va, vb)
  return { metric, a: summarize(va), b: summarize(vb), diff, verdict: verdictOf(diff, metric.better) }
}

export interface RequestComparison {
  name: string
  method: string | null
  path: string | null
  a: Summary | null
  b: Summary | null
  diff: Difference | null
  verdict: Verdict
}

/** Per-request energy compared by request (matched on method + path, else name). */
export function compareRequests(a: RunSummary[], b: RunSummary[]): RequestComparison[] {
  const ra = requestEnergy(a)
  const rb = requestEnergy(b)
  const key = (r: { method: string | null; path: string | null; name: string }) => (r.method && r.path ? `${r.method} ${r.path}` : r.name)
  const keys = [...new Set([...ra.map(key), ...rb.map(key)])]
  return keys.map((k) => {
    const x = ra.find((r) => key(r) === k)
    const y = rb.find((r) => key(r) === k)
    const diff = x && y ? welch(x.values, y.values) : null
    const any = (x ?? y)!
    return { name: any.name, method: any.method, path: any.path, a: x?.energy ?? null, b: y?.energy ?? null, diff, verdict: verdictOf(diff, 'lower') }
  }).sort((p, q) => (q.a?.mean ?? q.b?.mean ?? 0) - (p.a?.mean ?? p.b?.mean ?? 0))
}

export interface Fingerprint {
  instrument: string
  loadModel: string
  windowS: number | null
  mix: string
  profile: string
  /** Where the load went (shown, not required to match: addresses differ between setups). */
  target: string
}

/** What must match for the two manifests to be comparable. */
export function fingerprint(content: unknown): Fingerprint {
  const c = (content ?? {}) as Record<string, any>
  const config = c.workload?.config ?? {}
  const instrument = c.measurement?.instruments?.[0]
  return {
    instrument: instrument ? `${instrument.kind} on ${String(instrument.resource_id ?? '').replace(/^reg:channel\//, '')}` : '—',
    loadModel: typeof config.rate_rps === 'number' ? `fixed ${config.rate_rps} req/s` : c.workload ? `closed loop, ${config.concurrency ?? '?'} workers` : '—',
    windowS: typeof c.method?.measurement_window_s === 'number' ? c.method.measurement_window_s : null,
    mix: (config.requests ?? []).map((r: any) => `${r.method ?? 'GET'} ${r.path}×${r.weight ?? 1}`).join(', ') || '—',
    profile: c.method?.profile === 'per_request' ? 'each request separately' : 'whole mix',
    target: typeof config.target_url === 'string' && config.target_url ? config.target_url : '—',
  }
}

/** True when either side has whole-mix runs for this metric (per-request profiles have none). */
export function hasMixData(rows: MetricComparison[]): boolean {
  return rows.some((r) => r.a.n > 0 || r.b.n > 0)
}

/**
 * The headline for a per-request comparison: how many request types differ
 * clearly, naming them, or that none do; null when no request is on both sides.
 */
export function requestHeadline(requests: RequestComparison[]): string | null {
  const both = requests.filter((r) => r.a && r.b)
  if (both.length === 0) return null
  const judged = both.filter((r) => r.verdict !== 'insufficient')
  if (judged.length === 0) return 'Run at least two repetitions on each side to compare energy per request type.'
  const clear = judged.filter((r) => r.verdict === 'better' || r.verdict === 'worse')
  const of = `${clear.length} of ${judged.length} request type${judged.length === 1 ? '' : 's'}`
  if (clear.length === 0) {
    return `No request type differs clearly in net energy per request: every 95% interval of B − A includes zero (${judged.length} compared).`
  }
  const named = clear.map((r) => `${r.name} (B ${r.verdict === 'better' ? 'lower' : 'higher'})`).join(', ')
  return `${of} differ${clear.length === 1 ? 's' : ''} clearly in net energy per request: ${named}. For the others the 95% interval of B − A includes zero.`
}
