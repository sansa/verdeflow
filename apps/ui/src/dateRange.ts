// Calendar-day ranges in the user's local time zone, for filtering by date.
// Days are 'YYYY-MM-DD' keys; a range is inclusive at both ends, and either end
// may be open (null).

export interface DateRange {
  from: string | null
  to: string | null
}

export const ALL_DATES: DateRange = { from: null, to: null }

export function dayKey(date: Date): string {
  const y = date.getFullYear()
  const m = String(date.getMonth() + 1).padStart(2, '0')
  const d = String(date.getDate()).padStart(2, '0')
  return `${y}-${m}-${d}`
}

export function parseDay(key: string): Date {
  const [y, m, d] = key.split('-').map(Number)
  return new Date(y, m - 1, d)
}

export function addDays(key: string, days: number): string {
  const date = parseDay(key)
  date.setDate(date.getDate() + days)
  return dayKey(date)
}

/** Whether a timestamp falls on a day inside the range (local time). */
export function inRange(timestamp: string, range: DateRange): boolean {
  const key = dayKey(new Date(timestamp))
  return (range.from === null || key >= range.from) && (range.to === null || key <= range.to)
}

export function isEmpty(range: DateRange): boolean {
  return range.from === null && range.to === null
}

const SHORT: Intl.DateTimeFormatOptions = { month: 'short', day: 'numeric' }
const LONG: Intl.DateTimeFormatOptions = { month: 'short', day: 'numeric', year: 'numeric' }

export function rangeLabel(range: DateRange, today = dayKey(new Date())): string {
  const { from, to } = range
  if (!from && !to) return 'All dates'
  const fmt = (key: string, withYear: boolean) => parseDay(key).toLocaleDateString(undefined, withYear ? LONG : SHORT)
  if (from && to && from === to) return from === today ? 'Today' : fmt(from, true)
  if (from && to) {
    const sameYear = from.slice(0, 4) === to.slice(0, 4)
    return `${fmt(from, !sameYear)} – ${fmt(to, true)}`
  }
  if (from) return `Since ${fmt(from, true)}`
  return `Until ${fmt(to as string, true)}`
}

export interface RangePreset {
  label: string
  range: (today: string) => DateRange
}

export const PRESETS: RangePreset[] = [
  { label: 'Today', range: (t) => ({ from: t, to: t }) },
  { label: 'Yesterday', range: (t) => ({ from: addDays(t, -1), to: addDays(t, -1) }) },
  { label: 'Last 7 days', range: (t) => ({ from: addDays(t, -6), to: t }) },
  { label: 'Last 30 days', range: (t) => ({ from: addDays(t, -29), to: t }) },
  { label: 'This month', range: (t) => ({ from: `${t.slice(0, 8)}01`, to: t }) },
  { label: 'All dates', range: () => ALL_DATES },
]

/** The 6x7 grid of day keys for a month view, weeks starting on Monday. */
export function monthGrid(year: number, month: number): string[] {
  const first = new Date(year, month, 1)
  const offset = (first.getDay() + 6) % 7 // Monday = 0
  const start = new Date(year, month, 1 - offset)
  return Array.from({ length: 42 }, (_, i) => dayKey(new Date(start.getFullYear(), start.getMonth(), start.getDate() + i)))
}
