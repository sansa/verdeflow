import { describe, expect, it } from 'vitest'
import type { RunSummary } from './api/types'
import { loadStats, manifestStats } from './stats'

let seq = 0
function run(outcome: 'valid' | 'partial' | 'failed' | null, energy: number | null, state: RunSummary['state'] = 'finished'): RunSummary {
  seq += 1
  return {
    public_id: `run-${seq}`, manifest_id: 1, repetition_index: seq, state,
    created_at: '2026-12-01T00:00:00Z', updated_at: '2026-12-01T00:00:00Z',
    attempt_count: 1, latest_attempt_state: outcome ? 'succeeded' : 'pending',
    latest_result: outcome && {
      public_id: `res-${seq}`, measurement_outcome: outcome, measurement_class: 'software_estimated',
      gross_energy_j: energy, coverage: { known: true, fraction: 1 }, created_at: '2026-12-01T00:00:00Z',
    },
  }
}

describe('manifestStats', () => {
  it('summarizes valid runs: mean, sample SD, CV, range, and mean power', () => {
    const s = manifestStats([run('valid', 10), run('valid', 12), run('valid', 14)], 5)
    expect(s.n).toBe(3)
    expect(s.meanJ).toBe(12)
    expect(s.sdJ).toBeCloseTo(2) // sample SD of 10, 12, 14
    expect(s.cvPct).toBeCloseTo(16.667, 2)
    expect([s.minJ, s.maxJ]).toEqual([10, 14])
    expect(s.meanW).toBeCloseTo(2.4)
  })

  it('excludes partial and failed runs from energy statistics but counts them', () => {
    const s = manifestStats([run('valid', 10), run('partial', 67), run('failed', null), run(null, null, 'active')])
    expect(s.meanJ).toBe(10)
    expect(s.n).toBe(1)
    expect([s.valid, s.partial, s.failed]).toEqual([1, 1, 1])
    expect(s.withResult).toBe(3)
    expect(s.total).toBe(4)
    expect(s.inProgress).toBe(1)
  })

  it('reports no spread from a single run and nothing without valid runs', () => {
    expect(manifestStats([run('valid', 10)]).sdJ).toBeNull()
    const none = manifestStats([run('partial', 5)], 5)
    expect([none.meanJ, none.sdJ, none.minJ, none.meanW]).toEqual([null, null, null, null])
  })

  it('omits mean power when the window is unknown', () => {
    expect(manifestStats([run('valid', 10)]).meanW).toBeNull()
  })
})

describe('loadStats', () => {
  const latency = (p50: number, p95: number) => ({ p50, p95, p99: p95 + 1, max: p95 + 5 })
  const loadRun = (requests: number, rps: number, p50: number, perRequest = true): RunSummary => ({
    ...run('valid', 100),
    condition: 'load',
    load: { kind: 'http_load', target: 'h:1', paths: ['/a'], concurrency: 4, requests, ok: requests - 1, http_errors: 1,
      transport_errors: 0, duration_s: 60, rps, latency_ms: latency(p50, p50 * 3),
      per_request: perRequest ? [{ name: 'list', method: 'GET', path: '/a', weight: 1, requests, ok: requests - 1,
        http_errors: 1, transport_errors: 0, latency_ms: latency(p50, p50 * 3) }] : [] },
  })

  it('summarizes throughput, latency, errors, power by condition, and net energy per request', () => {
    const runs: RunSummary[] = [
      { ...run('valid', 120), condition: 'baseline', mean_power_w: 2 },
      { ...loadRun(1000, 100, 2), mean_power_w: 6, net_power_w: 4, net_mj_per_request: 2 },
      { ...run('valid', 240), condition: 'baseline', mean_power_w: 4 },
      { ...loadRun(3000, 300, 4), mean_power_w: 8, net_power_w: 4, net_mj_per_request: 4 },
    ]
    const s = loadStats(runs)
    expect([s.loadRuns, s.baselineRuns, s.requests, s.errors]).toEqual([2, 2, 4000, 2])
    expect(s.meanRps).toBe(200)
    expect(s.p50).toBe(3) // mean of per-run p50s, not pooled
    expect(s.errorRatePct).toBeCloseTo(0.05)
    expect([s.loadedPowerW, s.baselinePowerW, s.netPowerW]).toEqual([7, 3, 4])
    expect(s.netMjPerRequest).toBe(3)
    expect(s.netMjPerRequestSd).toBeCloseTo(Math.SQRT2)
    expect(s.perRequest).toEqual([{ name: 'list', method: 'GET', path: '/a', requests: 4000, errors: 2, p50: 3, p95: 9 }])
  })

  it('keeps baseline runs out of the energy statistics', () => {
    const runs: RunSummary[] = [
      { ...run('valid', 999), condition: 'baseline' },
      { ...run('valid', 10), condition: 'load' },
    ]
    const s = manifestStats(runs)
    expect([s.total, s.n, s.meanJ]).toEqual([1, 1, 10])
  })
})

describe('inference', () => {
  it('matches Student t tables', async () => {
    const { tCdf, tQuantile } = await import('./stats')
    expect(tCdf(0, 5)).toBeCloseTo(0.5, 10)
    expect(tQuantile(0.975, 10)).toBeCloseTo(2.228, 3)
    expect(tQuantile(0.975, 2)).toBeCloseTo(4.303, 3)
    expect(tQuantile(0.975, 1000)).toBeCloseTo(1.962, 3)
    expect(tCdf(2.228, 10)).toBeCloseTo(0.975, 3)
  })

  it("computes Welch's difference, CI, and p-value", async () => {
    const { welch, summarize } = await import('./stats')
    // a: mean 10, var 1 (n=4); b: mean 8, var 1 (n=4): se = sqrt(1/4 + 1/4), df = 6
    const d = welch([9, 9.5, 10.5, 11].map((x) => x), [7, 7.5, 8.5, 9])!
    expect(d.diff).toBeCloseTo(-2, 10)
    expect(d.df).toBeCloseTo(6, 6)
    const half = 2.447 * Math.sqrt(0.8333 / 4 + 0.8333 / 4)
    expect(d.lo).toBeCloseTo(-2 - half, 2)
    expect(d.hi).toBeCloseTo(-2 + half, 2)
    expect(d.p).toBeLessThan(0.05)
    expect(d.pct).toBeCloseTo(-20, 6)
    expect(welch([1], [2, 3])).toBeNull()
    const s = summarize([2, 4, 6])
    expect([s.n, s.mean, s.sd]).toEqual([3, 4, 2])
    expect(s.ci95).toBeCloseTo(4.303 * (2 / Math.sqrt(3)), 3)
  })
})

describe('requestEnergy', () => {
  it('ranks request types by measured net energy per request', async () => {
    const { requestEnergy } = await import('./stats')
    const prof = (index: number, name: string, mj: number): RunSummary => ({
      ...run('valid', 100), condition: 'load', request_index: index, request_name: name, net_mj_per_request: mj,
      load: { kind: 'http_load', target: 'h:1', paths: ['/x'], concurrency: 4, requests: 1000, ok: 1000, http_errors: 0, transport_errors: 0,
        duration_s: 10, rps: 100, latency_ms: { p50: 2, p95: 4, p99: 5, max: 6 }, late: 3,
        per_request: [{ name, method: 'GET', path: `/x${index}`, weight: 1, requests: 1000, ok: 1000, http_errors: 0, transport_errors: 0, latency_ms: { p50: 2, p95: 4, p99: 5, max: 6 } }] },
    })
    const rows = requestEnergy([prof(0, 'cheap', 1), prof(1, 'pricey', 5), prof(0, 'cheap', 1.2), prof(1, 'pricey', 4.6),
      { ...run('valid', 50), condition: 'baseline' }])
    expect(rows.map((r) => r.name)).toEqual(['pricey', 'cheap'])
    expect(rows[0].energy.mean).toBeCloseTo(4.8)
    expect(rows[0].energy.n).toBe(2)
    expect(rows[0].path).toBe('/x1')
    expect(rows[0].late).toBe(6)
  })
})

describe('median and outliers', () => {
  it('computes medians', async () => {
    const { median } = await import('./stats')
    expect(median([3, 1, 2])).toBe(2)
    expect(median([4, 1, 3, 2])).toBe(2.5)
    expect(median([])).toBeNull()
  })

  it('flags a run far from the median, robustly (MAD), but not ordinary spread', async () => {
    const { outlierIndices } = await import('./stats')
    // TeaStore category listing, quiet rerun: one run at 140 mJ among ~20.
    expect(outlierIndices([140.2, 19.1, 23.0, 21.4, 18.3])).toEqual([0])
    expect(outlierIndices([3.92, 3.62, 3.77, 3.84, 3.54])).toEqual([]) // PetClinic add owner: no outlier
    expect(outlierIndices([1, 2, 99])).toEqual([]) // fewer than 4 runs: not judged
    expect(outlierIndices([5, 5, 5, 5, 9])).toEqual([]) // MAD 0: not judged
  })
})
