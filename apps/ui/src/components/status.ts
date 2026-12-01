// Shared status vocabulary for StatusPill and StatusDot: which colour variant
// a lifecycle, outcome, or registry state maps to, and how it is labelled.
import type { ProjectActivity } from '../api/types'

export type Variant = 'success' | 'warning' | 'danger' | 'info' | 'neutral'

export const VARIANTS: Record<string, Variant> = {
  // measurement outcomes
  valid: 'success',
  partial: 'warning',
  failed: 'danger',
  // attempt / run lifecycle
  succeeded: 'success',
  finished: 'success',
  running: 'info',
  active: 'info',
  pending: 'neutral',
  cancelled: 'neutral',
  // manifest / artifact
  accepted: 'success',
  draft: 'neutral',
  sealed: 'success',
  rejected: 'danger',
  // registry commissioning
  available: 'success',
  commissioning: 'info',
  planned: 'neutral',
  maintenance: 'warning',
  quarantined: 'danger',
  retired: 'neutral',
}

export function variantFor(state: string): Variant {
  return VARIANTS[state] ?? 'neutral'
}

export function sentenceCase(s: string): string {
  const t = s.replace(/_/g, ' ')
  return t.charAt(0).toUpperCase() + t.slice(1)
}

/** The project's status dot, from its run activity (the projects list). */
export function projectStatus(a?: ProjectActivity): { variant: Variant; label: string } {
  if (!a) return { variant: 'neutral', label: 'Unknown' }
  if (a.active_runs > 0) return { variant: 'info', label: `${a.active_runs} run${a.active_runs === 1 ? '' : 's'} in progress` }
  switch (a.last_run_state) {
    case 'finished': return { variant: 'success', label: 'Last run finished' }
    case 'failed': return { variant: 'danger', label: 'Last run failed' }
    case 'cancelled': return { variant: 'warning', label: 'Last run cancelled' }
    default: return { variant: 'neutral', label: 'No runs yet' }
  }
}

/**
 * A device's (instrument's) status dot, summarising its channels: any
 * quarantined → red; under maintenance → amber; being commissioned → blue;
 * otherwise green if any channel is available; grey if it has none in use.
 */
export function deviceStatus(channelStates: string[]): { variant: Variant; label: string } {
  const count = (st: string) => channelStates.filter((c) => c === st).length
  const of = (n: number, what: string) => `${n} of ${channelStates.length} channel${channelStates.length === 1 ? '' : 's'} ${what}`
  if (channelStates.length === 0) return { variant: 'neutral', label: 'No channels' }
  if (count('quarantined')) return { variant: 'danger', label: of(count('quarantined'), 'quarantined') }
  if (count('maintenance')) return { variant: 'warning', label: of(count('maintenance'), 'in maintenance') }
  if (count('commissioning')) return { variant: 'info', label: of(count('commissioning'), 'commissioning') }
  if (count('available')) return { variant: 'success', label: of(count('available'), 'available') }
  return { variant: 'neutral', label: count('retired') === channelStates.length ? 'Retired' : 'Not commissioned' }
}
