import { describe, expect, it } from 'vitest'
import type { RunSummary } from './api/types'
import { manifestStats } from './stats'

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
