import { useEffect, useRef, useState } from 'react'

/**
 * Open/close state for a popover anchored in `ref`: closes on a click outside
 * it or on Escape (returning focus to the trigger, if given).
 */
export function usePopover<T extends HTMLElement = HTMLDivElement>(trigger?: React.RefObject<HTMLElement | null>) {
  const [open, setOpen] = useState(false)
  const ref = useRef<T>(null)

  useEffect(() => {
    if (!open) return
    const onPointer = (e: MouseEvent) => {
      if (ref.current && !ref.current.contains(e.target as Node)) setOpen(false)
    }
    const onKey = (e: KeyboardEvent) => {
      if (e.key === 'Escape') {
        setOpen(false)
        trigger?.current?.focus()
      }
    }
    document.addEventListener('mousedown', onPointer)
    document.addEventListener('keydown', onKey)
    return () => {
      document.removeEventListener('mousedown', onPointer)
      document.removeEventListener('keydown', onKey)
    }
  }, [open, trigger])

  return { open, setOpen, ref }
}
