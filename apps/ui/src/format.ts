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

/** "just now", "5m ago", "3h ago", "2d ago". */
export function ago(iso: string): string {
  const secs = Math.max(0, Math.round((Date.now() - new Date(iso).getTime()) / 1000))
  if (secs < 60) return 'just now'
  if (secs < 3600) return `${Math.round(secs / 60)}m ago`
  if (secs < 86400) return `${Math.round(secs / 3600)}h ago`
  return `${Math.round(secs / 86400)}d ago`
}
