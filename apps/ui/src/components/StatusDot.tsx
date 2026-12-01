import { sentenceCase, variantFor, type Variant } from './status'

/**
 * A small colour-coded circle for a status: green (ok), amber (attention), red
 * (problem), blue (in progress, pulsing), grey (idle / not started). The label
 * is exposed as a tooltip and to screen readers, since colour alone carries no
 * meaning for everyone.
 */
export function StatusDot({ state, variant, label, pulse }: {
  state?: string
  variant?: Variant
  label?: string
  pulse?: boolean
}) {
  const v = variant ?? variantFor(state ?? '')
  const text = label ?? (state ? sentenceCase(state) : v)
  const animate = pulse ?? v === 'info'
  return (
    <span className={`status-dot ${v}${animate ? ' pulse' : ''}`} role="img" aria-label={text} title={text} />
  )
}
