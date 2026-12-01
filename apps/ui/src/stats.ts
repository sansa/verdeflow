// Summary statistics over a manifest's runs (its repetitions).
//
// Energy statistics use only runs whose latest result is `valid`: a partial or
// failed measurement covers less than the intended window (or nothing), so
// averaging it in would misstate the energy. Counts of every outcome are kept so
// the excluded runs stay visible.
import type { RunSummary } from './api/types'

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

export function manifestStats(runs: RunSummary[], windowS?: number | null): ManifestStats {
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
