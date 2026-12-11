// The runs table's filters, sent to the server (RunsQuery) rather than applied
// to a loaded list, so long run histories are filtered before they are paged.
import type { RunsQuery, RunSummary, SeriesOption } from './api/types'
import { addDays, ALL_DATES, parseDay, type DateRange } from './dateRange'

export type TableRun = RunSummary & { revision?: number }

export interface Filters {
  dates: DateRange
  state: string
  outcome: string
  measurementClass: string
  attempt: string
  condition: string // load | baseline | prime
  series: string // a series' public id
  seriesLabel: string
}

export const NO_FILTERS: Filters = { dates: ALL_DATES, state: '', outcome: '', measurementClass: '', attempt: '', condition: '', series: '', seriesLabel: '' }

/**
 * The server query for the filters. Dates are local calendar days: from the
 * start of the first day (inclusive) to the start of the day after the last
 * (exclusive), as ISO timestamps.
 */
export function filtersToQuery(f: Filters): RunsQuery {
  return {
    state: f.state || undefined,
    outcome: f.outcome || undefined,
    measurement_class: f.measurementClass || undefined,
    attempt: f.attempt || undefined,
    condition: f.condition || undefined,
    started_from: f.dates.from ? parseDay(f.dates.from).toISOString() : undefined,
    started_to: f.dates.to ? parseDay(addDays(f.dates.to, 1)).toISOString() : undefined,
    series: f.series || undefined,
    series_label: f.seriesLabel || undefined,
  }
}

export function isFiltered(f: Filters): boolean {
  return !!(f.dates.from || f.dates.to || f.state || f.outcome || f.measurementClass || f.attempt || f.condition || f.series || f.seriesLabel)
}

/** The active filters in words, e.g. "series “Desktop idle” · outcome valid" (empty when none). */
export function describeFilters(f: Filters, series: SeriesOption[] = []): string {
  const parts: string[] = []
  if (f.series) parts.push(`series “${series.find((s) => s.id === f.series)?.name ?? f.series}”`)
  if (f.seriesLabel) parts.push(`label “${f.seriesLabel}”`)
  if (f.condition) parts.push(`condition ${f.condition}`)
  if (f.outcome) parts.push(`outcome ${f.outcome}`)
  if (f.state) parts.push(`run state ${f.state}`)
  if (f.attempt) parts.push(`attempt ${f.attempt}`)
  if (f.measurementClass) parts.push(`class ${f.measurementClass.replace('_', ' ')}`)
  if (f.dates.from || f.dates.to) parts.push(`started ${f.dates.from ?? '…'} – ${f.dates.to ?? '…'}`)
  return parts.join(' · ')
}

/** Distinct labels of the series options, sorted. */
export function seriesLabels(series: SeriesOption[] = []): string[] {
  return [...new Set(series.map((s) => s.label).filter((l): l is string => !!l))].sort()
}
