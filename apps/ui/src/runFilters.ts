// Client-side filtering of a runs table: by start date, run state, outcome of
// the latest result, measurement class, and latest attempt state.
import type { RunSummary } from './api/types'
import { ALL_DATES, inRange, type DateRange } from './dateRange'

export type TableRun = RunSummary & { revision?: number }

export interface Filters {
  dates: DateRange
  state: string
  outcome: string
  measurementClass: string
  attempt: string
  condition: string // load | baseline
}

export const NO_FILTERS: Filters = { dates: ALL_DATES, state: '', outcome: '', measurementClass: '', attempt: '', condition: '' }

/** Whether a run passes every active filter. */
export function matches(run: TableRun, f: Filters): boolean {
  const result = run.latest_result
  return inRange(run.created_at, f.dates)
    && (!f.state || run.state === f.state)
    && (!f.attempt || run.latest_attempt_state === f.attempt)
    && (!f.outcome || (f.outcome === 'none' ? !result : result?.measurement_outcome === f.outcome))
    && (!f.measurementClass || result?.measurement_class === f.measurementClass)
    && (!f.condition || (run.condition ?? 'load') === f.condition)
}

