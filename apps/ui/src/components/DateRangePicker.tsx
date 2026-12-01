import { useRef, useState, type KeyboardEvent } from 'react'
import { addDays, dayKey, monthGrid, parseDay, PRESETS, rangeLabel, type DateRange } from '../dateRange'
import { usePopover } from './usePopover'

const WEEKDAYS = ['Mo', 'Tu', 'We', 'Th', 'Fr', 'Sa', 'Su']

/**
 * A themed date-range picker: a trigger showing the range, and a popover with
 * presets and a month calendar. Click a start day, then an end day (the range
 * previews on hover); clicking before the start restarts the range. Arrow keys
 * move between days, Enter picks, Escape closes.
 */
export function DateRangePicker({ value, onChange, ariaLabel = 'Date range' }: {
  value: DateRange
  onChange: (range: DateRange) => void
  ariaLabel?: string
}) {
  const trigger = useRef<HTMLButtonElement>(null)
  const { open, setOpen, ref } = usePopover(trigger)
  // Today's date, read once when the picker mounts.
  const [today] = useState(() => dayKey(new Date()))
  const [view, setView] = useState(() => parseDay(value.to ?? value.from ?? today))
  const [draft, setDraft] = useState<DateRange>(value)
  const [hover, setHover] = useState<string | null>(null)
  const [focusDay, setFocusDay] = useState<string>(value.from ?? today)
  const grid = useRef<HTMLDivElement>(null)

  function show() {
    setDraft(value)
    setView(parseDay(value.to ?? value.from ?? today))
    setFocusDay(value.from ?? today)
    setOpen(true)
  }

  function apply(range: DateRange) {
    onChange(range)
    setOpen(false)
    trigger.current?.focus()
  }

  function pick(day: string) {
    // A start is set and no end yet, and the day is on or after it: complete the range.
    if (draft.from && !draft.to && day >= draft.from) {
      apply({ from: draft.from, to: day })
    } else {
      setDraft({ from: day, to: null })
    }
  }

  function moveFocus(day: string) {
    setFocusDay(day)
    const d = parseDay(day)
    if (d.getMonth() !== view.getMonth() || d.getFullYear() !== view.getFullYear()) setView(new Date(d.getFullYear(), d.getMonth(), 1))
    requestAnimationFrame(() => grid.current?.querySelector<HTMLButtonElement>(`[data-day="${day}"]`)?.focus())
  }

  function onGridKey(e: KeyboardEvent<HTMLDivElement>) {
    const step = { ArrowLeft: -1, ArrowRight: 1, ArrowUp: -7, ArrowDown: 7 }[e.key]
    if (step) { e.preventDefault(); moveFocus(addDays(focusDay, step)) }
  }

  const month = view.getMonth()
  const year = view.getFullYear()
  const days = monthGrid(year, month)
  // The end shown while choosing: the hovered day, once a start is set.
  const previewEnd = draft.from && !draft.to && hover && hover >= draft.from ? hover : draft.to
  const isEmptyValue = !value.from && !value.to

  return (
    <div className="date-range" ref={ref}>
      <button
        ref={trigger} type="button" className={`select-trigger date-range-trigger${isEmptyValue ? '' : ' set'}`}
        aria-haspopup="dialog" aria-expanded={open} aria-label={`${ariaLabel}: ${rangeLabel(value, today)}`}
        onClick={() => (open ? setOpen(false) : show())}
      >
        <svg width="13" height="13" viewBox="0 0 14 14" aria-hidden="true">
          <rect x="1.5" y="2.5" width="11" height="10" rx="2" fill="none" stroke="currentColor" strokeWidth="1.2" />
          <path d="M1.5 5.5h11M4.5 1v3M9.5 1v3" stroke="currentColor" strokeWidth="1.2" strokeLinecap="round" />
        </svg>
        <span className="select-value">{rangeLabel(value, today)}</span>
      </button>
      {open && (
        <div className="date-range-panel" role="dialog" aria-label={ariaLabel}>
          <div className="date-range-presets">
            {PRESETS.map((p) => {
              const r = p.range(today)
              const active = r.from === value.from && r.to === value.to
              return (
                <button key={p.label} type="button" className={`date-preset${active ? ' active' : ''}`} onClick={() => apply(r)}>
                  {p.label}
                </button>
              )
            })}
          </div>
          <div className="date-range-calendar">
            <div className="cal-head">
              <button type="button" className="cal-nav" aria-label="Previous month" onClick={() => setView(new Date(year, month - 1, 1))}>‹</button>
              <span className="cal-title" aria-live="polite">{view.toLocaleDateString(undefined, { month: 'long', year: 'numeric' })}</span>
              <button type="button" className="cal-nav" aria-label="Next month" onClick={() => setView(new Date(year, month + 1, 1))}>›</button>
            </div>
            <div className="cal-grid" role="grid" ref={grid} onKeyDown={onGridKey} onMouseLeave={() => setHover(null)}>
              {WEEKDAYS.map((w) => <span key={w} className="cal-weekday" role="columnheader">{w}</span>)}
              {days.map((day) => {
                const inMonth = parseDay(day).getMonth() === month
                const isStart = day === draft.from
                const isEnd = day === previewEnd
                const between = draft.from && previewEnd && day > draft.from && day < previewEnd
                const future = day > today
                const cls = ['cal-day', inMonth ? '' : 'outside', isStart || isEnd ? 'edge' : '', between ? 'between' : '',
                  day === today ? 'today' : '', future ? 'future' : ''].filter(Boolean).join(' ')
                return (
                  <button
                    key={day} type="button" className={cls} data-day={day} role="gridcell"
                    tabIndex={day === focusDay ? 0 : -1} aria-selected={Boolean(isStart || isEnd || between)}
                    aria-label={parseDay(day).toLocaleDateString(undefined, { weekday: 'long', month: 'long', day: 'numeric', year: 'numeric' })}
                    onMouseEnter={() => setHover(day)} onFocus={() => setFocusDay(day)} onClick={() => pick(day)}
                  >
                    {parseDay(day).getDate()}
                  </button>
                )
              })}
            </div>
            <div className="cal-foot">
              <span className="muted tiny">
                {draft.from && !draft.to ? 'Now pick an end day' : 'Pick a start day'}
              </span>
              <div className="row" style={{ gap: 6 }}>
                {draft.from && !draft.to && (
                  <button type="button" className="btn sm" onClick={() => apply({ from: draft.from, to: draft.from })}>Just this day</button>
                )}
                <button type="button" className="btn sm" onClick={() => apply({ from: null, to: null })}>Clear</button>
              </div>
            </div>
          </div>
        </div>
      )}
    </div>
  )
}
