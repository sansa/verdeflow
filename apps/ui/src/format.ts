// Shared display formatting for energy results.

export type Coverage = { known: boolean; fraction: number | null } | null | undefined

export function energyLabel(j: number | null | undefined): string {
  if (j === null || j === undefined) return '—'
  return `${j.toLocaleString(undefined, { maximumFractionDigits: 2 })} J`
}

export function coverageLabel(cov: Coverage): string {
  if (!cov) return '—'
  if (cov.known === false || cov.fraction == null) return 'unknown'
  return `${Math.round(cov.fraction * 100)}%`
}
