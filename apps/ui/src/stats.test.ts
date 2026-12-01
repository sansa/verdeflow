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
