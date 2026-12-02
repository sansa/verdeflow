import { useMemo, useState } from 'react'
import { Link, useNavigate } from 'react-router-dom'
import { isEmpty } from '../dateRange'
import { matches, NO_FILTERS, type Filters, type TableRun } from '../runFilters'
import { coverageLabel, energyLabel } from '../format'
import { DateRangePicker } from './DateRangePicker'
import { Select, type SelectOption } from './Select'
import { StatusDot } from './StatusDot'
import { StatusPill } from './StatusPill'
import { sentenceCase } from './status'

const dotted = (states: string[], all: string): SelectOption[] => [
  { value: '', label: all },
  ...states.map((s) => ({ value: s, label: sentenceCase(s), icon: <StatusDot state={s} pulse={false} /> })),
]

const STATE_OPTIONS = dotted(['pending', 'active', 'finished', 'failed', 'cancelled'], 'Any state')
const ATTEMPT_OPTIONS = dotted(['pending', 'running', 'succeeded', 'failed', 'cancelled'], 'Any attempt')
const OUTCOME_OPTIONS: SelectOption[] = [
  ...dotted(['valid', 'partial', 'failed'], 'Any outcome'),
  { value: 'none', label: 'No result yet', icon: <StatusDot variant="neutral" label="No result" /> },
]
const CONDITION_OPTIONS: SelectOption[] = [
  { value: '', label: 'Load & baseline' },
  { value: 'load', label: 'Loaded runs' },
  { value: 'baseline', label: 'Idle baselines' },
  { value: 'prime', label: 'Warm-up (prime) runs' },
]
const CLASS_OPTIONS: SelectOption[] = [
  { value: '', label: 'Any class' },
  ...['hardware_measured', 'software_estimated', 'simulated', 'imported'].map((c) => ({ value: c, label: sentenceCase(c) })),
]

/**
 * A runs table with a filter bar: date range, run state, outcome, measurement
 * class, and latest attempt state. Filtering is client-side over the loaded
 * runs. `showManifest` adds a manifest-revision column (the plan page).
 */
export function RunsTable({ projectId, runs, showManifest = false, emptyText = 'No runs yet.' }: {
  projectId: string
  runs: TableRun[]
  showManifest?: boolean
  emptyText?: string
}) {
  const navigate = useNavigate()
  const [filters, setFilters] = useState<Filters>(NO_FILTERS)
  const set = <K extends keyof Filters>(key: K, value: Filters[K]) => setFilters((f) => ({ ...f, [key]: value }))
  const shown = useMemo(() => runs.filter((r) => matches(r, filters)), [runs, filters])
  const filtered = !isEmpty(filters.dates) || filters.state || filters.outcome || filters.measurementClass || filters.attempt
    || filters.condition
  const hasBaselines = runs.some((r) => r.condition === 'baseline')
  const hasLoad = runs.some((r) => r.load?.kind === 'http_load')

  return (
    <div className="card runs-card">
      <div className="runs-toolbar">
        <div className="section-title" style={{ margin: 0 }}>Runs</div>
        {runs.length > 0 && (
          <div className="filter-bar" role="group" aria-label="Filter runs">
            <DateRangePicker value={filters.dates} onChange={(v) => set('dates', v)} ariaLabel="Started" />
            <Select size="sm" ariaLabel="Run state" value={filters.state} options={STATE_OPTIONS} onChange={(v) => set('state', v)} />
            <Select size="sm" ariaLabel="Outcome" value={filters.outcome} options={OUTCOME_OPTIONS} onChange={(v) => set('outcome', v)} />
            <Select size="sm" ariaLabel="Measurement class" value={filters.measurementClass} options={CLASS_OPTIONS}
              onChange={(v) => set('measurementClass', v)} style={{ minWidth: 150 }} />
            <Select size="sm" ariaLabel="Latest attempt" value={filters.attempt} options={ATTEMPT_OPTIONS} onChange={(v) => set('attempt', v)} />
            {hasBaselines && (
              <Select size="sm" ariaLabel="Condition" value={filters.condition} options={CONDITION_OPTIONS} onChange={(v) => set('condition', v)} />
            )}
            {filtered && <button type="button" className="btn sm ghost" onClick={() => setFilters(NO_FILTERS)}>Clear filters</button>}
          </div>
        )}
      </div>
      {runs.length > 0 && (
        <div className="muted tiny runs-count" aria-live="polite">
          {filtered ? `Showing ${shown.length} of ${runs.length} runs` : `${runs.length} run${runs.length === 1 ? '' : 's'}`}
        </div>
      )}
      {runs.length === 0 ? <p className="muted tiny runs-empty">{emptyText}</p> : shown.length === 0 ? (
        <p className="muted tiny runs-empty">
          No runs match these filters. <button type="button" className="link-button" onClick={() => setFilters(NO_FILTERS)}>Clear filters</button>
        </p>
      ) : (
        <table className="table">
          <thead>
            <tr>
              <th>Run</th>{showManifest && <th>Manifest</th>}{hasBaselines && <th>Condition</th>}<th>Started</th><th>Run state</th><th>Attempt</th><th>Outcome</th><th>Class</th>
              <th style={{ textAlign: 'right' }}>Gross energy</th><th style={{ textAlign: 'right' }}>Coverage</th>
              {hasLoad && <th style={{ textAlign: 'right' }}>Req/s</th>}
              {hasBaselines && <th style={{ textAlign: 'right' }} title="Net energy per request against its idle baseline">Net / req</th>}
            </tr>
          </thead>
          <tbody>
            {shown.map((run) => {
              const result = run.latest_result
              return (
                <tr key={run.public_id} className="clickable" onClick={() => navigate(`/projects/${projectId}/runs/${run.public_id}`)}>
                  <td>
                    <Link to={`/projects/${projectId}/runs/${run.public_id}`} onClick={(e) => e.stopPropagation()}>
                      <code>{run.public_id.slice(0, 8)}</code>
                    </Link> <span className="muted tiny">#{run.repetition_index}</span>
                  </td>
                  {showManifest && <td className="muted tiny">{run.revision !== undefined ? `#${run.revision}` : '—'}</td>}
                  {hasBaselines && (
                    <td>
                      <span className={`pill${run.condition === 'load' || !run.condition ? ' info' : run.condition === 'prime' ? ' warning' : ''}`}
                        title={run.condition === 'prime' ? "The series' warm-up run: excluded from statistics" : undefined}>
                        {run.condition === 'baseline' ? 'Baseline' : run.condition === 'prime' ? 'Prime' : 'Load'}
                      </span>
                      {run.request_name && <div className="muted tiny" style={{ marginTop: 3 }}>{run.request_name}</div>}
                    </td>
                  )}
                  <td className="muted tiny">{new Date(run.created_at).toLocaleString()}</td>
                  <td><StatusPill state={run.state} /></td>
                  <td>{run.latest_attempt_state ? <StatusPill state={run.latest_attempt_state} /> : <span className="muted">—</span>}</td>
                  <td>{result
                    ? <span className="row" style={{ gap: 6 }}><StatusDot state={result.measurement_outcome} pulse={false} />{sentenceCase(result.measurement_outcome)}</span>
                    : <span className="muted tiny">no result</span>}</td>
                  <td className="muted tiny">{result ? sentenceCase(result.measurement_class) : '—'}</td>
                  <td style={{ textAlign: 'right' }}>{energyLabel(result?.gross_energy_j)}</td>
                  <td style={{ textAlign: 'right' }}>{result ? coverageLabel(result.coverage) : '—'}</td>
                  {hasLoad && <td style={{ textAlign: 'right' }}>{run.load?.kind === 'http_load' ? run.load.rps.toFixed(0) : '—'}</td>}
                  {hasBaselines && <td style={{ textAlign: 'right' }}>{typeof run.net_mj_per_request === 'number' ? `${run.net_mj_per_request.toFixed(2)} mJ` : '—'}</td>}
                </tr>
              )
            })}
          </tbody>
        </table>
      )}
    </div>
  )
}
