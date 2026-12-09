import { describe, expect, it } from 'vitest'
import type { RunSummary } from './api/types'
import { compareMetric, compareRequests, fingerprint, hasMixData, METRICS, requestHeadline, verdictOf, type RequestComparison } from './compare'

let seq = 0
const runWith = (over: Partial<RunSummary>): RunSummary => ({
  public_id: `r${(seq += 1)}`, manifest_id: 1, repetition_index: seq, state: 'finished', created_at: '', updated_at: '',
  attempt_count: 1, latest_attempt_state: 'succeeded', condition: 'load',
  latest_result: { public_id: 'x', measurement_outcome: 'valid', measurement_class: 'software_estimated', gross_energy_j: 1, coverage: null, created_at: '' },
  ...over,
})

describe('compare', () => {
  it('gives a verdict only when the CI excludes zero, in the metric\'s good direction', () => {
    expect(verdictOf({ diff: -1, pct: -10, lo: -2, hi: -0.5, df: 4, p: 0.01 }, 'lower')).toBe('better')
    expect(verdictOf({ diff: -1, pct: -10, lo: -2, hi: -0.5, df: 4, p: 0.01 }, 'higher')).toBe('worse')
    expect(verdictOf({ diff: -1, pct: -10, lo: -2, hi: 0.5, df: 4, p: 0.2 }, 'lower')).toBe('no_difference')
    expect(verdictOf(null, 'lower')).toBe('insufficient')
  })

  it('compares net energy per request from loaded mix runs only', () => {
    const net = METRICS.find((m) => m.key === 'net_mj')!
    const a = [2.0, 2.1, 2.2].map((v) => runWith({ net_mj_per_request: v }))
    const b = [1.5, 1.6, 1.55].map((v) => runWith({ net_mj_per_request: v }))
    const ignored = [runWith({ condition: 'baseline', net_mj_per_request: 99 }), runWith({ request_index: 0, net_mj_per_request: 99 })]
    const c = compareMetric(net, [...a, ...ignored], b)
    expect(c.a.n).toBe(3)
    expect(c.verdict).toBe('better')
    expect(c.diff!.pct!).toBeCloseTo(-26.2, 1)
  })

  it('matches request types across manifests', () => {
    const prof = (index: number, path: string, mj: number) => runWith({
      request_index: index, request_name: path, net_mj_per_request: mj,
      load: { kind: 'http_load', target: 'h', paths: [path], concurrency: 1, requests: 1, ok: 1, http_errors: 0, transport_errors: 0, duration_s: 1, rps: 1,
        latency_ms: { p50: 1, p95: 1, p99: 1, max: 1 },
        per_request: [{ name: path, method: 'GET', path, weight: 1, requests: 1, ok: 1, http_errors: 0, transport_errors: 0, latency_ms: { p50: 1, p95: 1, p99: 1, max: 1 } }] },
    })
    const rows = compareRequests([prof(0, '/a', 3), prof(0, '/a', 3.2), prof(1, '/b', 1)], [prof(1, '/a', 2), prof(1, '/a', 2.1)])
    const a = rows.find((r) => r.path === '/a')!
    expect(a.verdict).toBe('better')
    expect(rows.find((r) => r.path === '/b')!.b).toBeNull()
  })

  it('fingerprints the setup that must match', () => {
    const f = fingerprint({
      method: { measurement_window_s: 60, profile: 'per_request' },
      workload: { kind: 'http_load', config: { rate_rps: 500, target_url: 'http://10.42.0.2:9966', requests: [{ method: 'POST', path: 'api/x', weight: 2 }] } },
      measurement: { instruments: [{ kind: 'rapl', resource_id: 'reg:channel/package-0' }] },
    })
    expect(f).toEqual({ instrument: 'rapl on package-0', loadModel: 'fixed 500 req/s', windowS: 60, mix: 'POST api/x×2', profile: 'each request separately', target: 'http://10.42.0.2:9966' })
  })
})

describe('compare: consistent samples', () => {
  it('leaves partial runs out of every metric', () => {
    const p50 = METRICS.find((m) => m.key === 'p50')!
    const load = (p: number) => ({ kind: 'http_load' as const, target: 'h', paths: [], concurrency: 1, requests: 10, ok: 10, http_errors: 0,
      transport_errors: 0, duration_s: 1, rps: 10, latency_ms: { p50: p, p95: p, p99: p, max: p } })
    const valid = [runWith({ load: load(2) }), runWith({ load: load(3) })]
    const cold = runWith({ load: load(7000), latest_result: { public_id: 'y', measurement_outcome: 'partial', measurement_class: 'software_estimated', gross_energy_j: 1, coverage: null, created_at: '' } })
    expect(p50.values([...valid, cold])).toEqual([2, 3])
  })
})

describe('compare: prime runs', () => {
  it('leaves the series warm-up run out', () => {
    const net = METRICS.find((m) => m.key === 'net_mj')!
    expect(net.values([runWith({ net_mj_per_request: 2 }), runWith({ condition: 'prime', net_mj_per_request: 50 })])).toEqual([2])
  })
})

describe('compare: per-request profiles', () => {
  const s = (mean: number) => ({ n: 5, mean, sd: 1, ci95: 1 })
  const req = (name: string, verdict: RequestComparison['verdict'], b = true): RequestComparison =>
    ({ name, method: 'GET', path: `/${name}`, a: s(1), b: b ? s(2) : null, diff: null, verdict })

  it('has no whole-mix data when every loaded run belongs to one request', () => {
    const perRequest = [1, 2].map((v) => runWith({ request_index: 0, net_mj_per_request: v }))
    expect(hasMixData(METRICS.map((m) => compareMetric(m, perRequest, perRequest)))).toBe(false)
    const mix = [1, 2].map((v) => runWith({ net_mj_per_request: v }))
    expect(hasMixData(METRICS.map((m) => compareMetric(m, mix, perRequest)))).toBe(true)
  })

  it('names the request types that differ clearly', () => {
    expect(requestHeadline([req('d1', 'no_difference'), req('d3', 'worse'), req('d0', 'no_difference')]))
      .toBe('1 of 3 request types differs clearly in net energy per request: d3 (B higher). For the others the 95% interval of B − A includes zero.')
    expect(requestHeadline([req('d1', 'no_difference')])).toMatch(/^No request type differs clearly/)
    expect(requestHeadline([req('d1', 'insufficient')])).toMatch(/at least two repetitions/)
    expect(requestHeadline([req('d1', 'better', false)])).toBeNull()
  })
})
