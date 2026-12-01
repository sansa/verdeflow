import { useCallback, useEffect, useId, useRef, useState, type ReactNode } from 'react'
import { ConfirmContext, type ConfirmOptions } from './confirm'

interface Pending extends ConfirmOptions {
  resolve: (ok: boolean) => void
}

/**
 * Provides useConfirm(): a themed modal dialog instead of the browser's
 * confirm(). It is a real dialog (role="alertdialog", aria-modal): focus moves
 * to Cancel (the safe choice), Tab stays inside, Escape or the backdrop cancels,
 * and focus returns to where it was.
 */
export function ConfirmProvider({ children }: { children: ReactNode }) {
  const [pending, setPending] = useState<Pending | null>(null)

  const confirm = useCallback((options: ConfirmOptions) => new Promise<boolean>((resolve) => {
    setPending({ ...options, resolve })
  }), [])

  return (
    <ConfirmContext.Provider value={confirm}>
      {children}
      {pending && (
        <ConfirmDialog
          options={pending}
          onClose={(ok) => { pending.resolve(ok); setPending(null) }}
        />
      )}
    </ConfirmContext.Provider>
  )
}

function ConfirmDialog({ options, onClose }: { options: ConfirmOptions; onClose: (ok: boolean) => void }) {
  const titleId = useId()
  const messageId = useId()
  const dialog = useRef<HTMLDivElement>(null)
  const cancel = useRef<HTMLButtonElement>(null)
  // Held in a ref so the focus effect runs once per dialog, not on every render.
  const close = useRef(onClose)
  useEffect(() => { close.current = onClose })

  useEffect(() => {
    const previous = document.activeElement as HTMLElement | null
    cancel.current?.focus()
    const onKey = (e: KeyboardEvent) => {
      if (e.key === 'Escape') { e.preventDefault(); close.current(false) }
      if (e.key === 'Tab' && dialog.current) {
        const focusable = [...dialog.current.querySelectorAll<HTMLElement>('button')]
        const first = focusable[0]
        const last = focusable[focusable.length - 1]
        if (e.shiftKey && document.activeElement === first) { e.preventDefault(); last.focus() }
        else if (!e.shiftKey && document.activeElement === last) { e.preventDefault(); first.focus() }
      }
    }
    document.addEventListener('keydown', onKey)
    return () => {
      document.removeEventListener('keydown', onKey)
      previous?.focus()
    }
  }, [])

  return (
    <div className="modal-backdrop" onMouseDown={(e) => { if (e.target === e.currentTarget) onClose(false) }}>
      <div
        ref={dialog} className={`modal${options.tone === 'danger' ? ' danger' : ''}`}
        role="alertdialog" aria-modal="true" aria-labelledby={titleId} aria-describedby={options.message ? messageId : undefined}
      >
        <div className="modal-head">
          {options.tone === 'danger' && (
            <span className="modal-icon" aria-hidden="true">
              <svg width="16" height="16" viewBox="0 0 16 16"><path d="M8 1.8 15 14H1L8 1.8Z" fill="none" stroke="currentColor" strokeWidth="1.4" strokeLinejoin="round" /><path d="M8 6.2v3.6M8 11.6v.1" stroke="currentColor" strokeWidth="1.6" strokeLinecap="round" /></svg>
            </span>
          )}
          <h2 id={titleId} className="modal-title">{options.title}</h2>
        </div>
        {options.message && <p id={messageId} className="modal-message">{options.message}</p>}
        <div className="modal-actions">
          <button ref={cancel} type="button" className="btn" onClick={() => onClose(false)}>{options.cancelLabel ?? 'Cancel'}</button>
          <button type="button" className={`btn ${options.tone === 'danger' ? 'danger' : 'primary'}`} onClick={() => onClose(true)}>
            {options.confirmLabel ?? 'Confirm'}
          </button>
        </div>
      </div>
    </div>
  )
}
