// The runs table's filters, sent to the server (RunsQuery) rather than applied
// to a loaded list, so long run histories are filtered before they are paged.
import type { RunsQuery, RunSummary } from './api/types'
import { addDays, ALL_DATES, parseDay, type DateRange } from './dateRange'

export type TableRun = RunSummary & { revision?: number }

export interface Filters {
  dates: DateRange
  state: string
  outcome: string
  measurementClass: string
  attempt: string
  condition: string // load | baseline | prime
}

export const NO_FILTERS: Filters = { dates: ALL_DATES, state: '', outcome: '', measurementClass: '', attempt: '', condition: '' }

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
  }
}

export function isFiltered(f: Filters): boolean {
  return !!(f.dates.from || f.dates.to || f.state || f.outcome || f.measurementClass || f.attempt || f.condition)
}
