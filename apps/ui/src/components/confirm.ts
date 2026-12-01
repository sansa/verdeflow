import { createContext, useContext } from 'react'

export interface ConfirmOptions {
  title: string
  message?: string
  confirmLabel?: string // default "Confirm"
  cancelLabel?: string // default "Cancel"
  tone?: 'danger' | 'default' // danger: a destructive action, red confirm button
}

export type ConfirmFn = (options: ConfirmOptions) => Promise<boolean>

export const ConfirmContext = createContext<ConfirmFn | null>(null)

/**
 * A themed replacement for window.confirm: `if (!(await confirm({...}))) return`.
 * Needs a <ConfirmProvider> above it (main.tsx).
 */
export function useConfirm(): ConfirmFn {
  const confirm = useContext(ConfirmContext)
  if (!confirm) throw new Error('useConfirm needs a <ConfirmProvider>')
  return confirm
}
