import { useId, useRef, useState, type CSSProperties, type KeyboardEvent, type ReactNode } from 'react'
import { usePopover } from './usePopover'

export interface SelectOption<V extends string = string> {
  value: V
  label: string
  hint?: string // secondary text under the label
  icon?: ReactNode // e.g. a StatusDot
  disabled?: boolean
}

/**
 * A themed dropdown in place of the browser's native <select>. It follows the
 * ARIA select-only combobox pattern: the trigger is a combobox button, the list
 * a listbox. Keys: Enter / Space / ArrowDown open; ArrowUp / ArrowDown / Home /
 * End move; Enter / Space choose; Escape closes; typing a letter jumps to the
 * next option starting with it.
 */
export function Select<V extends string = string>({
  value, onChange, options, placeholder = 'Select…', disabled, id, ariaLabel, style, size,
}: {
  value: V | ''
  onChange: (value: V) => void
  options: SelectOption<V>[]
  placeholder?: string
  disabled?: boolean
  id?: string
  ariaLabel?: string
  style?: CSSProperties
  size?: 'sm'
}) {
  const trigger = useRef<HTMLButtonElement>(null)
  const { open, setOpen, ref } = usePopover(trigger)
  const listId = useId()
  const selectedIndex = options.findIndex((o) => o.value === value)
  const [active, setActive] = useState(0)
  const selected = options[selectedIndex]

  function show() {
    setActive(selectedIndex >= 0 ? selectedIndex : firstEnabled(options, 0, 1))
    setOpen(true)
  }

  function choose(index: number) {
    const option = options[index]
    if (!option || option.disabled) return
    onChange(option.value)
    setOpen(false)
    trigger.current?.focus()
  }

  function onKeyDown(e: KeyboardEvent<HTMLButtonElement>) {
    if (disabled) return
    if (!open) {
      if (['Enter', ' ', 'ArrowDown', 'ArrowUp'].includes(e.key)) { e.preventDefault(); show() }
      return
    }
    switch (e.key) {
      case 'ArrowDown': e.preventDefault(); setActive((i) => firstEnabled(options, i + 1, 1, i)); break
      case 'ArrowUp': e.preventDefault(); setActive((i) => firstEnabled(options, i - 1, -1, i)); break
      case 'Home': e.preventDefault(); setActive(firstEnabled(options, 0, 1)); break
      case 'End': e.preventDefault(); setActive(firstEnabled(options, options.length - 1, -1)); break
      case 'Enter': case ' ': e.preventDefault(); choose(active); break
      case 'Tab': setOpen(false); break
      default:
        if (e.key.length === 1) {
          const key = e.key.toLowerCase()
          const order = options.map((_, i) => (active + 1 + i) % options.length)
          const match = order.find((i) => !options[i].disabled && options[i].label.toLowerCase().startsWith(key))
          if (match !== undefined) setActive(match)
        }
    }
  }

  return (
    <div className={`select${size === 'sm' ? ' sm' : ''}`} ref={ref} style={style}>
      <button
        ref={trigger} id={id} type="button" className="select-trigger" disabled={disabled}
        role="combobox" aria-haspopup="listbox" aria-expanded={open} aria-controls={listId} aria-label={ariaLabel}
        aria-activedescendant={open ? `${listId}-${active}` : undefined}
        onClick={() => (open ? setOpen(false) : show())} onKeyDown={onKeyDown}
      >
        <span className={`select-value${selected ? '' : ' placeholder'}`}>
          {selected?.icon}{selected ? selected.label : placeholder}
        </span>
        <svg className="select-chevron" width="10" height="10" viewBox="0 0 10 10" aria-hidden="true">
          <path d="M2 3.5 5 6.5 8 3.5" fill="none" stroke="currentColor" strokeWidth="1.4" strokeLinecap="round" strokeLinejoin="round" />
        </svg>
      </button>
      {open && (
        <ul className="select-menu" role="listbox" id={listId} aria-label={ariaLabel}>
          {options.map((o, i) => (
            <li
              key={o.value} id={`${listId}-${i}`} role="option" aria-selected={o.value === value} aria-disabled={o.disabled}
              className={`select-option${i === active ? ' active' : ''}${o.value === value ? ' selected' : ''}${o.disabled ? ' disabled' : ''}`}
              onMouseEnter={() => !o.disabled && setActive(i)}
              onMouseDown={(e) => e.preventDefault()} onClick={() => choose(i)}
            >
              {o.icon}
              <span className="select-option-text">
                {o.label}
                {o.hint && <span className="select-option-hint">{o.hint}</span>}
              </span>
              {o.value === value && (
                <svg className="select-check" width="12" height="12" viewBox="0 0 12 12" aria-hidden="true">
                  <path d="M2.5 6.2 5 8.5 9.5 3.5" fill="none" stroke="currentColor" strokeWidth="1.6" strokeLinecap="round" strokeLinejoin="round" />
                </svg>
              )}
            </li>
          ))}
        </ul>
      )}
    </div>
  )
}

/** The next enabled index from `start` stepping by `step`, or `fallback`. */
function firstEnabled(options: SelectOption<string>[], start: number, step: 1 | -1, fallback = 0): number {
  for (let i = start; i >= 0 && i < options.length; i += step) {
    if (!options[i].disabled) return i
  }
  return fallback
}
