type Variant = 'success' | 'warning' | 'danger' | 'info' | 'neutral'

const VARIANTS: Record<string, Variant> = {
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

function sentenceCase(s: string): string {
  const t = s.replace(/_/g, ' ')
  return t.charAt(0).toUpperCase() + t.slice(1)
}

export function StatusPill({ state, label }: { state: string; label?: string }) {
  const variant = VARIANTS[state] ?? 'neutral'
  const cls = variant === 'neutral' ? 'pill' : `pill ${variant}`
  return (
    <span className={cls}>
      <span className="dot" />
      {label ?? sentenceCase(state)}
    </span>
  )
}
