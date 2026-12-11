import { useEffect, useRef, useState } from 'react'
import { Link, useNavigate } from 'react-router-dom'
import type { RunSort, RunsPage, RunsQuery } from '../api/types'
import { coverageLabel, energyLabel } from '../format'
import { filtersToQuery, isFiltered, NO_FILTERS, seriesLabels, type Filters } from '../runFilters'
import { DateRangePicker } from './DateRangePicker'
import { Pagination } from './Pagination'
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
  { value: '', label: 'All conditions' },
  { value: 'load', label: 'Loaded runs' },
  { value: 'baseline', label: 'Idle baselines' },
  { value: 'prime', label: 'Warm-up (prime) runs' },
]
const CLASS_OPTIONS: SelectOption[] = [
  { value: '', label: 'Any class' },
  ...['hardware_measured', 'software_estimated', 'simulated', 'imported'].map((c) => ({ value: c, label: sentenceCase(c) })),
]

/** Sort direction a column starts with when first clicked. */
const FIRST_DIR: Record<RunSort, 'asc' | 'desc'> = {
  started: 'desc', repetition: 'desc', revision: 'desc', state: 'asc', outcome: 'asc',
  energy: 'desc', power: 'desc', rps: 'desc', p95: 'desc', net_mj: 'desc',
}

function SortHeader({ label, sortKey, sort, dir, onSort, align = 'left', title }: {
  label: string; sortKey: RunSort; sort: RunSort; dir: 'asc' | 'desc'
  onSort: (key: RunSort) => void; align?: 'left' | 'right'; title?: string
}) {
  const active = sort === sortKey
  return (
    <th style={{ textAlign: align }} aria-sort={active ? (dir === 'asc' ? 'ascending' : 'descending') : 'none'} title={title}>
      <button type="button" className={`sort-header${active ? ' active' : ''}`} onClick={() => onSort(sortKey)}
        style={{ justifyContent: align === 'right' ? 'flex-end' : 'flex-start' }}>
        {label}
        <span className="sort-arrow" aria-hidden="true">{active ? (dir === 'asc' ? '▲' : '▼') : '↕'}</span>
      </button>
    </th>
  )
}

/**
 * A runs table paginated, filtered, and sorted on the server (RunsQuery), so
 * long run histories are never loaded whole. The filter bar (date range, run
 * state, outcome, class, attempt, condition) and the sortable column headers
 * build the query; `fetchPage` loads one page. `loadTest` adds the condition,
 * req/s, and net-energy columns; `showManifest` the manifest revision (the plan
 * page); `refreshKey` re-fetches the current page when it changes (e.g. while a
 * series runs).
 *
 * With `filters` and `onFiltersChange` the page owns the filters, so its
 * summaries can use exactly the runs the table shows; `onPage` reports each
 * loaded page (its series options and filtered outcome counts).
 */
export function RunsTable({ projectId, fetchPage, showManifest = false, loadTest = false, emptyText = 'No runs yet.', refreshKey,
  filters: controlled, onFiltersChange, onPage }: {
  projectId: string
  fetchPage: (query: RunsQuery) => Promise<RunsPage>
  showManifest?: boolean
  loadTest?: boolean
  emptyText?: string
  refreshKey?: number | string
  filters?: Filters
  onFiltersChange?: (filters: Filters) => void
  onPage?: (page: RunsPage) => void
}) {
  const navigate = useNavigate()
  const [own, setOwn] = useState<Filters>(NO_FILTERS)
  const filters = controlled ?? own
  const setFilters = (next: Filters | ((f: Filters) => Filters)) => {
    const value = typeof next === 'function' ? next(filters) : next
    if (onFiltersChange) onFiltersChange(value); else setOwn(value)
  }
  const [sort, setSort] = useState<RunSort>('started')
  const [dir, setDir] = useState<'asc' | 'desc'>('desc')
  const [page, setPage] = useState(1)
  const [perPage, setPerPage] = useState(25)
  const [data, setData] = useState<RunsPage | null>(null)
  const [loading, setLoading] = useState(true)
  const [error, setError] = useState<string | null>(null)
  const latest = useRef(0)

  const query: RunsQuery = { ...filtersToQuery(filters), sort, dir, page, per_page: perPage }
  const queryKey = JSON.stringify(query)
  useEffect(() => {
    // Only the newest request may update the table; a slow older one is ignored.
    const id = ++latest.current
    fetchPage(JSON.parse(queryKey) as RunsQuery)
      .then((r) => { if (id === latest.current) { setData(r); setError(null); onPage?.(r) } })
      .catch(() => { if (id === latest.current) setError('Could not load runs.') })
      .finally(() => { if (id === latest.current) setLoading(false) })
  }, [queryKey, refreshKey, fetchPage]) // eslint-disable-line react-hooks/exhaustive-deps

  const update = (fn: () => void) => { setLoading(true); fn() }
  const setFilter = <K extends keyof Filters>(key: K, value: Filters[K]) =>
    update(() => { setFilters((f) => ({ ...f, [key]: value })); setPage(1) })
  const onSort = (key: RunSort) => update(() => {
    if (key === sort) setDir((d) => (d === 'asc' ? 'desc' : 'asc'))
    else { setSort(key); setDir(FIRST_DIR[key]) }
    setPage(1)
  })
  const clear = () => update(() => { setFilters(NO_FILTERS); setPage(1) })

  const runs = data?.runs ?? []
  const total = data?.pagination.total ?? 0
  const unfiltered = data?.unfiltered_total ?? 0
  const filtered = isFiltered(filters)
  const h = { sort, dir, onSort }
  const seriesOptions = data?.series_options ?? []
  const labels = seriesLabels(seriesOptions)
  const showSeries = seriesOptions.length > 1 || labels.length > 0

  return (
    <div className="card runs-card">
      <div className="runs-toolbar">
        <div className="section-title" style={{ margin: 0 }}>Runs</div>
        {unfiltered > 0 && (
          <div className="filter-bar" role="group" aria-label="Filter runs">
            {showSeries && (
              <Select size="sm" ariaLabel="Series" value={filters.series} onChange={(v) => setFilter('series', v)} style={{ minWidth: 150 }}
                options={[{ value: '', label: 'Any series' }, ...seriesOptions.map((o) => ({
                  value: o.id, label: `${showManifest ? `#${o.revision} · ` : ''}${o.name}${o.label ? ` (${o.label})` : ''}` }))]} />
            )}
            {labels.length > 0 && (
              <Select size="sm" ariaLabel="Series label" value={filters.seriesLabel} onChange={(v) => setFilter('seriesLabel', v)}
                options={[{ value: '', label: 'Any label' }, ...labels.map((l) => ({ value: l, label: l }))]} />
            )}
            <DateRangePicker value={filters.dates} onChange={(v) => setFilter('dates', v)} ariaLabel="Started" />
            <Select size="sm" ariaLabel="Run state" value={filters.state} options={STATE_OPTIONS} onChange={(v) => setFilter('state', v)} />
            <Select size="sm" ariaLabel="Outcome" value={filters.outcome} options={OUTCOME_OPTIONS} onChange={(v) => setFilter('outcome', v)} />
            <Select size="sm" ariaLabel="Measurement class" value={filters.measurementClass} options={CLASS_OPTIONS}
              onChange={(v) => setFilter('measurementClass', v)} style={{ minWidth: 150 }} />
            <Select size="sm" ariaLabel="Latest attempt" value={filters.attempt} options={ATTEMPT_OPTIONS} onChange={(v) => setFilter('attempt', v)} />
            {loadTest && (
              <Select size="sm" ariaLabel="Condition" value={filters.condition} options={CONDITION_OPTIONS} onChange={(v) => setFilter('condition', v)} />
            )}
            {filtered && <button type="button" className="btn sm ghost" onClick={clear}>Clear filters</button>}
          </div>
        )}
      </div>
      {error && <div className="banner" style={{ margin: '0 16px 8px' }}>{error}</div>}
      {data && unfiltered === 0 ? <p className="muted tiny runs-empty">{emptyText}</p>
        : data && total === 0 ? (
          <p className="muted tiny runs-empty">
            No runs match these filters. <button type="button" className="link-button" onClick={clear}>Clear filters</button>
          </p>
        ) : (
          <div className={`runs-table-wrap${loading && data ? ' loading' : ''}`} aria-busy={loading}>
            <table className="table">
              <thead>
                <tr>
                  <SortHeader label="Run" sortKey="repetition" {...h} />
                  {showManifest && <SortHeader label="Manifest" sortKey="revision" {...h} />}
                  {showSeries && <th>Series</th>}
                  {loadTest && <th>Condition</th>}
                  <SortHeader label="Started" sortKey="started" {...h} />
                  <SortHeader label="Run state" sortKey="state" {...h} />
                  <th>Attempt</th>
                  <SortHeader label="Outcome" sortKey="outcome" {...h} />
                  <th>Class</th>
                  <SortHeader label="Gross energy" sortKey="energy" align="right" {...h} />
                  <th style={{ textAlign: 'right' }}>Coverage</th>
                  {loadTest && <SortHeader label="Req/s" sortKey="rps" align="right" {...h} />}
                  {loadTest && <SortHeader label="Net / req" sortKey="net_mj" align="right" title="Net energy per request against its idle baseline" {...h} />}
                </tr>
              </thead>
              <tbody>
                {!data && <tr><td colSpan={12} className="muted tiny">Loading…</td></tr>}
                {runs.map((run) => {
                  const result = run.latest_result
                  return (
                    <tr key={run.public_id} className="clickable" onClick={() => navigate(`/projects/${projectId}/runs/${run.public_id}`)}>
                      <td>
                        <Link to={`/projects/${projectId}/runs/${run.public_id}`} onClick={(e) => e.stopPropagation()}>
                          <code>{run.public_id.slice(0, 8)}</code>
                        </Link> <span className="muted tiny">#{run.repetition_index}</span>
                      </td>
                      {showManifest && <td className="muted tiny">{run.revision !== undefined ? `#${run.revision}` : '—'}</td>}
                      {showSeries && (
                        <td className="tiny">{run.series_name ?? <span className="muted">—</span>}
                          {run.series_label && <span className="pill" style={{ marginLeft: 6 }}>{run.series_label}</span>}</td>
                      )}
                      {loadTest && (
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
                      {loadTest && <td style={{ textAlign: 'right' }}>{run.load?.kind === 'http_load' ? run.load.rps.toFixed(0) : '—'}</td>}
                      {loadTest && <td style={{ textAlign: 'right' }}>{typeof run.net_mj_per_request === 'number' ? `${run.net_mj_per_request.toFixed(2)} mJ` : '—'}</td>}
                    </tr>
                  )
                })}
              </tbody>
            </table>
          </div>
        )}
      {data && total > 0 && (
        <Pagination page={data.pagination.page} perPage={data.pagination.per_page} total={total}
          totalPages={data.pagination.total_pages ?? Math.max(1, Math.ceil(total / data.pagination.per_page))}
          unfilteredTotal={filtered ? unfiltered : undefined} noun="run"
          onPage={(p) => update(() => setPage(p))} onPerPage={(n) => update(() => { setPerPage(n); setPage(1) })} />
      )}
    </div>
  )
}
