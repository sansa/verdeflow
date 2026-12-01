import { variantFor, sentenceCase } from './status'

export function StatusPill({ state, label }: { state: string; label?: string }) {
  const variant = variantFor(state)
  const cls = variant === 'neutral' ? 'pill' : `pill ${variant}`
  return (
    <span className={cls}>
      <span className="dot" />
      {label ?? sentenceCase(state)}
    </span>
  )
}
