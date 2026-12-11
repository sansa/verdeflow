import { useCallback, useEffect, useMemo, useState } from 'react'
import { useNavigate, useParams } from 'react-router-dom'
import { api, ApiError, saveFile } from '../api/client'
import type { Manifest, Plan, RunsQuery, RunSummary, Series, SeriesOption } from '../api/types'
import { describeFilters, filtersToQuery, isFiltered, NO_FILTERS, type Filters } from '../runFilters'
import { Breadcrumb } from '../components/Breadcrumb'
import { RunsTable } from '../components/RunsTable'
import { StatusPill } from '../components/StatusPill'
import { energyLabel } from '../format'
import { loadStats, manifestStats, requestEnergy } from '../stats'
import { RequestRankingCard } from '../components/RequestRankingCard'
import { LoadStatsCard } from '../components/LoadStatsCard'
import { SeriesCard, type SeriesNaming } from '../components/SeriesCard'
import { WorkloadCard } from '../components/WorkloadCard'
import { DeploymentCard } from '../components/DeploymentCard'
import { useConfirm } from '../components/confirm'

function windowOf(manifest: Manifest | null): number | null {
  const method = manifest?.content?.method as { measurement_window_s?: unknown } | undefined
  return typeof method?.measurement_window_s === 'number' ? method.measurement_window_s : null
}

/** Readable instrument names for figure captions. */
const INSTRUMENT_LABELS: Record<string, string> = {
  pi5_pmic: 'Raspberry Pi 5 PMIC (board DC rails)', powerjoular: 'PowerJoular (CPU power model)', rapl: 'Intel RAPL (CPU package)',
  codecarbon: 'CodeCarbon', utilization_tdp: 'CPU utilization × TDP', ina260: 'INA260 (DC rail)',
}

function instrumentOf(manifest: Manifest | null): string | null {
  const measurement = manifest?.content?.measurement as { instruments?: { kind?: string }[] } | undefined
  return measurement?.instruments?.[0]?.kind ?? null
}

function number(value: number | null, digits = 2): string {
  return value === null ? '—' : value.toLocaleString(undefined, { maximumFractionDigits: digits })
}

export function ManifestDetailPage() {
  const confirm = useConfirm()
  const { projectId = '', manifestId = '' } = useParams()
  const navigate = useNavigate()
  const id = Number(manifestId)
  const [projectName, setProjectName] = useState<string | null>(null)
  const [manifest, setManifest] = useState<Manifest | null>(null)
  const [plan, setPlan] = useState<Plan | null>(null)
  const [runs, setRuns] = useState<RunSummary[]>([])
  const [series, setSeries] = useState<Series[]>([])
  const [reloads, setReloads] = useState(0)
  const fetchRuns = useCallback((query: RunsQuery) => api.runsPage(projectId, id, query), [projectId, id])
  // The runs table's filters, owned here so the summary, ranking, figure and PDF use the same runs.
  const [filters, setFilters] = useState<Filters>(NO_FILTERS)
  const [seriesOptions, setSeriesOptions] = useState<SeriesOption[]>([])
  const filterKey = JSON.stringify(filtersToQuery(filters))
  const filtered = isFiltered(filters)
  const filterText = describeFilters(filters, seriesOptions)
  const [error, setError] = useState<string | null>(null)
  const [busy, setBusy] = useState(false)
  const [exporting, setExporting] = useState(false)

  const reportError = useCallback((err: unknown, fallback: string) => {
    setError(err instanceof ApiError ? `${fallback} (${err.message})` : fallback)
  }, [])

  const load = useCallback(async () => {
    try {
      const m = await api.manifest(projectId, id)
      setManifest(m.manifest)
      const [p, r, s] = await Promise.all([
        api.plan(projectId, m.manifest.plan_id),
        api.runs(projectId, id, JSON.parse(filterKey) as RunsQuery),
        api.series(projectId, id).catch(() => ({ series: [] as Series[] })),
      ])
      setPlan(p.plan)
      setRuns(r.runs) // every run matching the filters, for the statistics; the table pages on its own
      setSeries(s.series)
      setReloads((n) => n + 1)
    } catch (e) {
      reportError(e, 'Could not load manifest.')
    }
  }, [projectId, id, reportError, filterKey])

  useEffect(() => {
    api.project(projectId).then((r) => setProjectName(r.project.name)).catch(() => {})
    load()
  }, [projectId, load])

  // While a series runs, refresh its progress and the runs every few seconds.
  const seriesActive = series[0]?.state === 'queued' || series[0]?.state === 'pending' || series[0]?.state === 'running'
  useEffect(() => {
    if (!seriesActive) return
    const timer = setInterval(load, 3000)
    return () => clearInterval(timer)
  }, [seriesActive, load])

  const windowS = windowOf(manifest)
  const stats = useMemo(() => manifestStats(runs, windowS), [runs, windowS])
  const load_ = useMemo(() => loadStats(runs), [runs])
  const perRequest = useMemo(() => requestEnergy(runs), [runs])
  const content = manifest?.content as {
    repetitions?: number
    method?: { warmup_s?: number; measurement_window_s?: number; cooldown_s?: number; baseline?: string }
    workload?: { kind?: string }
  } | undefined
  const httpLoad = content?.workload?.kind === 'http_load'
  const requestCount = ((content?.workload as { config?: { requests?: unknown[] } } | undefined)?.config?.requests ?? []).length
  const rateConfig = (content?.workload as { config?: { rate_rps?: unknown } } | undefined)?.config?.rate_rps
  const rateRps = typeof rateConfig === 'number' ? rateConfig : null
  const perRequestProfile = (content?.method as { profile?: string } | undefined)?.profile === 'per_request'
  const perRunS = (httpLoad ? (content?.method?.warmup_s ?? 0) + 15 : 0) + (windowS ?? 5) + (content?.method?.cooldown_s ?? 0)

  async function startSeries(naming: SeriesNaming = {}) {
    setBusy(true); setError(null)
    try { await api.startSeries(projectId, id, false, naming); await load() }
    catch (e) { reportError(e, 'Could not start the series.') } finally { setBusy(false) }
  }

  async function queueSeries(naming: SeriesNaming = {}) {
    setBusy(true); setError(null)
    try { await api.startSeries(projectId, id, true, naming); await load() }
    catch (e) { reportError(e, 'Could not add the series to the queue.') } finally { setBusy(false) }
  }

  async function renameSeries(s: Series, naming: SeriesNaming) {
    setBusy(true); setError(null)
    try { await api.updateSeries(projectId, s.id, { name: naming.name ?? s.name, label: naming.label ?? '' }); await load() }
    catch (e) { reportError(e, 'Could not rename the series.') } finally { setBusy(false) }
  }

  async function cancelSeries(s: Series) {
    if (!(await confirm({ title: 'Cancel this series?', message: 'The run in progress finishes; no further runs start.', confirmLabel: 'Cancel series', cancelLabel: 'Keep running', tone: 'danger' }))) return
    setBusy(true); setError(null)
    try { await api.cancelSeries(projectId, s.id); await load() }
    catch (e) { reportError(e, 'Could not cancel the series.') } finally { setBusy(false) }
  }
  const classes = [...new Set(runs.flatMap((r) => (r.latest_result ? [r.latest_result.measurement_class] : [])))]
  const estimated = classes.some((c) => c !== 'hardware_measured')

  async function accept() {
    setBusy(true); setError(null)
    try { await api.acceptManifest(projectId, id); await load() }
    catch (e) { reportError(e, 'Could not accept manifest.') } finally { setBusy(false) }
  }

  async function discard() {
    if (!manifest || !plan) return
    if (!(await confirm({ title: `Discard draft manifest #${manifest.revision}?`, message: 'The draft is deleted. This cannot be undone.', confirmLabel: 'Discard draft', tone: 'danger' }))) return
    setBusy(true); setError(null)
    try {
      await api.discardManifest(projectId, id)
      navigate(`/projects/${projectId}/plans/${plan.id}`)
    } catch (e) { reportError(e, 'Could not discard manifest.') } finally { setBusy(false) }
  }

  async function exportRawData() {
    setExporting(true); setError(null)
    try {
      saveFile(await api.manifestExport(projectId, id))
    } catch (e) { reportError(e, 'Could not export raw data.') } finally { setExporting(false) }
  }

  const [reporting, setReporting] = useState(false)
  async function downloadReport() {
    setReporting(true); setError(null)
    try {
      saveFile(await api.manifestReport(projectId, id, filtersToQuery(filters)))
    } catch (e) { reportError(e, 'Could not create the PDF report.') } finally { setReporting(false) }
  }

  async function startRun() {
    setBusy(true); setError(null)
    try {
      const r = await api.startRun(projectId, id)
      navigate(`/projects/${projectId}/runs/${r.run.public_id}`)
    } catch (e) { reportError(e, 'Could not start run.') } finally { setBusy(false) }
  }

  const title = manifest ? `Manifest #${manifest.revision}` : 'Manifest'

  return (
    <>
    <Breadcrumb trail={[
      { label: 'Projects', to: '/projects' },
      { label: projectName ?? 'Project', to: `/projects/${projectId}` },
      { label: plan?.title ?? 'Plan', to: plan ? `/projects/${projectId}/plans/${plan.id}` : `/projects/${projectId}` },
      { label: title },
    ]} />
    <div className="page">
      <div className="page-head">
        <div className="page-head-text">
          <h1 className="page-title">{plan?.title ?? 'Plan'} · {title}</h1>
          <p className="page-sub">
            {manifest && <StatusPill state={manifest.state} />}{' '}
            {instrumentOf(manifest) && <span className="pill info">{instrumentOf(manifest)}</span>}{' '}
            {windowS !== null && <span className="muted tiny">{windowS} s window</span>}{' '}
            {manifest && <code className="muted tiny">{manifest.content_sha256.slice(0, 12)}</code>}
          </p>
        </div>
        {manifest && (
          <div className="page-actions">
            {manifest.state === 'accepted' && (
              <button className="btn" onClick={() => navigate(`/projects/${projectId}/compare?a=${id}`)}
                title="Compare this manifest's runs with another manifest's (A/B)">Compare…</button>
            )}
            <button className="btn" disabled={reporting} onClick={downloadReport}
              title="A VerdeFlow PDF report: setup, machine, request ranking chart and table, and every run">
              {reporting ? 'Creating PDF…' : 'Download PDF'}
            </button>
            <button className="btn" disabled={exporting || runs.length === 0} onClick={exportRawData}
              title="ZIP: manifest.json, runs.csv, and each run's results and retained samples">
              {exporting ? 'Exporting…' : 'Export raw data'}
            </button>
            {plan?.can_write && (manifest.state === 'draft' ? (
              <>
                <button className="btn" onClick={() => navigate(`/projects/${projectId}/plans/${plan.id}?edit=${id}`)}>Edit</button>
                <button className="btn" disabled={busy} onClick={discard}>Discard</button>
                <button className="btn primary" disabled={busy} onClick={accept}
                  title="Freeze this manifest so it can be run. Accepted manifests are immutable.">Accept</button>
              </>
            ) : (
              <>
                <button className="btn" onClick={() => navigate(`/projects/${projectId}/plans/${plan.id}?duplicate=${id}`)}
                  title="Start a new draft from this manifest's content">Duplicate as draft</button>
                {httpLoad
                  // A coordinated load test runs as a series: its agents are launched for it.
                  ? <button className="btn primary" disabled={busy || seriesActive} onClick={() => startSeries()}>Run series</button>
                  : <button className="btn primary" disabled={busy} onClick={startRun}>Start run</button>}
              </>
            ))}
          </div>
        )}
      </div>
      {error && <div className="banner">{error}</div>}

      {filtered && (
        <div className="banner filter-banner">
          Showing only runs matching <strong>{filterText}</strong>. The summary, request ranking, figure and PDF report use these runs.
          <button type="button" className="link-button" onClick={() => setFilters(NO_FILTERS)}>Show all runs</button>
        </div>
      )}

      {/* Paired sections sit side by side on wide screens; tables stay full width. */}
      <div className="dash-grid">
      <div className="card">
        <div className="section-title">Summary</div>
        {estimated && (
          <div className="banner" style={{
            borderColor: 'var(--border-info)', background: 'var(--bg-info)', color: 'var(--text-info)',
          }}>
            Not a commissioned physical measurement ({classes.map((c) => c.replace(/_/g, ' ')).join(', ')}).
          </div>
        )}
        <div className="metric-grid">
          <div className="metric">
            <div className="key">Runs</div>
            <div className="val">{stats.total}</div>
            <div className="sub">{stats.finished} finished{stats.inProgress > 0 ? ` · ${stats.inProgress} in progress` : ''}</div>
          </div>
          <div className="metric">
            <div className="key">Valid results</div>
            <div className="val">{stats.valid}<span className="muted" style={{ fontSize: 14 }}> / {stats.withResult}</span></div>
            <div className="sub">{stats.partial} partial · {stats.failed} failed</div>
          </div>
          <div className="metric">
            <div className="key">Mean gross energy</div>
            <div className="val green">{energyLabel(stats.meanJ)}</div>
            <div className="sub">
              {stats.n > 0 ? `over ${stats.n} valid run${stats.n === 1 ? '' : 's'}`
                : perRequestProfile && stats.valid > 0 ? 'per request type: see the ranking' : 'no valid runs yet'}
            </div>
          </div>
          <div className="metric">
            <div className="key">Spread (SD)</div>
            <div className="val">{stats.sdJ === null ? '—' : `± ${number(stats.sdJ)} J`}</div>
            <div className="sub">
              {stats.cvPct !== null ? `CV ${number(stats.cvPct, 1)}% · ` : stats.n === 1 ? 'needs 2+ valid runs · ' : ''}
              {stats.minJ !== null ? `range ${number(stats.minJ)}–${number(stats.maxJ)} J` : ''}
            </div>
          </div>
          <div className="metric">
            <div className="key">Mean power</div>
            <div className="val">{stats.meanW === null ? '—' : `${number(stats.meanW)} W`}</div>
            <div className="sub">{windowS !== null ? `over the ${windowS} s window` : 'window unknown'}</div>
          </div>
        </div>
        <p className="muted tiny" style={{ marginTop: 10, marginBottom: 0 }}>
          Energy statistics use valid runs only; partial and failed runs are counted but not averaged in.
          {perRequestProfile && ' Each request type runs on its own, so their energies are not averaged together: the request ranking compares them.'}
          {load_.baselineRuns > 0 && ` Idle-baseline runs (${load_.baselineRuns}) are a reference and are not included here.`}
        </p>
      </div>

      {manifest?.state === 'accepted' && (
        <SeriesCard projectId={projectId} series={series} perRunS={perRunS} canRun={!!plan?.can_write} busy={busy}
          plannedRuns={{ repetitions: content?.repetitions ?? 1, baseline: content?.method?.baseline === 'idle',
            loadsPerRepetition: perRequestProfile ? requestCount : 1,
            primeS: (content?.method as { series_warmup_s?: number } | undefined)?.series_warmup_s ?? 0 }}
          onStart={startSeries} onQueue={queueSeries} onCancel={cancelSeries} onRename={renameSeries} />
      )}

      {httpLoad && <WorkloadCard content={manifest?.content} />}

      {manifest?.state === 'accepted' && (
        <DeploymentCard projectId={projectId} manifestId={id} content={manifest.content as Record<string, unknown>} canDeploy={!!plan?.can_write} />
      )}

      {load_.loadRuns > 0 && <LoadStatsCard stats={load_} />}
      </div>

      {perRequest.length > 0 && (
        <RequestRankingCard rows={perRequest} context={{
          title: `${plan?.title ?? 'Plan'} · ${title}`,
          subtitle: [INSTRUMENT_LABELS[instrumentOf(manifest) ?? ''] ?? instrumentOf(manifest),
            rateRps !== null ? `${rateRps} req/s fixed rate` : null,
            windowS !== null ? `${windowS} s window` : null, filtered ? `runs: ${filterText}` : null].filter(Boolean).join(' · '),
        }} />
      )}

      <RunsTable projectId={projectId} fetchPage={fetchRuns} refreshKey={reloads} loadTest={httpLoad}
        filters={filters} onFiltersChange={setFilters} onPage={(pg) => setSeriesOptions(pg.series_options ?? [])}
        emptyText={httpLoad ? 'No runs yet. Click Run series.' : 'No runs yet. Click Start run.'} />

      {manifest?.content && (
        <div className="card">
          <details>
            <summary className="section-title" style={{ cursor: 'pointer' }}>Manifest content</summary>
            <pre className="input" style={{ whiteSpace: 'pre-wrap', marginTop: 8 }}>{JSON.stringify(manifest.content, null, 2)}</pre>
          </details>
        </div>
      )}
    </div>
    </>
  )
}
