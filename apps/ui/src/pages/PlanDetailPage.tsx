import { useCallback, useEffect, useRef, useState, type FormEvent } from 'react'
import { Link, useNavigate, useParams, useSearchParams } from 'react-router-dom'
import { api, ApiError, saveFile } from '../api/client'
import type { ContainerImage, DeviceHost, Plan, PlanManifestSummary, RunsPage, RunsQuery } from '../api/types'
import { describeFilters, filtersToQuery, isFiltered, NO_FILTERS, type Filters } from '../runFilters'
import { Breadcrumb } from '../components/Breadcrumb'
import { activityStatus, RUN_ACTIVITY_LEGEND } from '../components/status'
import { StatusDot } from '../components/StatusDot'
import { StatusLegend } from '../components/StatusLegend'
import { RunsTable } from '../components/RunsTable'
import { StatusPill } from '../components/StatusPill'
import { ago, energyLabel } from '../format'
import { buildManifest, ESTIMATORS, STARTER_CONTENT, type EstimatorKey } from '../manifestTemplates'
import { LoadTestForm } from '../components/LoadTestForm'
import { defaultDraft, draftToManifest, manifestToDraft, validateDraft, type LoadTestDraft } from '../loadTest'
import { Select } from '../components/Select'
import { machineName } from '../components/deviceAgent'
import { useConfirm } from '../components/confirm'

type MethodKey = EstimatorKey | 'http_load'

const METHODS: { key: MethodKey; label: string; hint: string }[] = [
  ...ESTIMATORS,
  { key: 'http_load', label: 'HTTP load test (coordinated)',
    hint: 'The load generator sends the request mix below to a running service for the measured window, after an untimed warm-up, while the chosen channel measures energy. With an idle baseline each repetition is paired with a no-load run, so net energy per request is reported. Submit, accept, then start it with "Run series" on the manifest.' },
]

/** The instrument plugin for a commissioned channel, from its instrument. */
function instrumentKind(model: string, driver: string | null): string {
  // Instruments added from a device agent's detected sources carry their kind as the driver.
  if (driver && ['ina260', 'pi5_pmic', 'powerjoular', 'codecarbon', 'rapl', 'utilization_tdp'].includes(driver)) return driver
  if (/rapl/i.test(model)) return 'rapl'
  if (/utilization|tdp/i.test(model)) return 'utilization_tdp'
  return 'rapl'
}

function Metric({ label, value, sub }: { label: string; value: string | number; sub?: string }) {
  return (
    <div className="metric">
      <div className="key">{label}</div>
      <div className="val">{value}</div>
      {sub && <div className="sub">{sub}</div>}
    </div>
  )
}

interface ManifestActions {
  onAccept: () => void
  onStartRun: () => void
  onRunSeries: () => void
  onEdit: () => void
  onDiscard: () => void
  onDuplicate: () => void
}

function ManifestCard({ projectId, manifest, canWrite, busy, editing, actions }: {
  projectId: string
  manifest: PlanManifestSummary
  canWrite: boolean
  busy: boolean
  editing: boolean
  actions: ManifestActions
}) {
  const a = manifest.activity
  const status = activityStatus(a)
  const withResult = a ? a.outcomes.valid + a.outcomes.partial + a.outcomes.failed : 0
  return (
    <div className="card">
      <div className="card-head">
        <StatusDot variant={status.variant} label={status.label} />
        <Link className="title" to={`/projects/${projectId}/manifests/${manifest.id}`}>Manifest #{manifest.revision}</Link>
        <span className="end"><StatusPill state={manifest.state} /></span>
      </div>
      <div className="row" style={{ flexWrap: 'wrap', gap: 6 }}>
        {(manifest.instruments ?? []).map((kind) => <span key={kind} className="pill info">{kind}</span>)}
        {typeof manifest.measurement_window_s === 'number' && <span className="muted tiny">{manifest.measurement_window_s} s window</span>}
        <code className="muted tiny">{manifest.content_sha256.slice(0, 12)}</code>
      </div>
      {a && (
        <>
          <div className="card-stats">
            <span><strong>{a.runs}</strong> run{a.runs === 1 ? '' : 's'}</span>
            {withResult > 0 && (
              <span title="Outcome of each run's latest result">
                <strong>{a.outcomes.valid}</strong> valid · {a.outcomes.partial} partial · {a.outcomes.failed} failed
              </span>
            )}
          </div>
          <div className="card-stats">
            {a.per_request && a.mean_energy_j === null ? (
              <span title="Each request type runs on its own; the manifest's request ranking compares them">
                Energy <strong>per request type</strong> · see the ranking
              </span>
            ) : (
              <span title={`Mean over ${a.valid_n} valid loaded run${a.valid_n === 1 ? '' : 's'}; baselines, warm-up runs, and partial or failed results are excluded`}>
                Mean energy <strong>{energyLabel(a.mean_energy_j)}</strong>
                {a.sd_energy_j !== null && <> ± {energyLabel(a.sd_energy_j)}</>}
              </span>
            )}
          </div>
        </>
      )}
      <div className="card-foot spread">
        <span>{status.label}{a?.last_run_at && a.active_runs === 0 ? ` · ${ago(a.last_run_at)}` : ''}</span>
        <Link to={`/projects/${projectId}/manifests/${manifest.id}`}>{a && a.runs > 0 ? 'View runs →' : 'Open →'}</Link>
      </div>
      {canWrite && (
        <div className="row" style={{ gap: 6, flexWrap: 'wrap' }}>
          {manifest.state === 'draft' ? (
            <>
              <button className="btn sm primary" disabled={busy} onClick={actions.onAccept}
                title="Freeze this manifest so it can be run. Accepted manifests are immutable.">Accept</button>
              <button className="btn sm" disabled={busy || editing} onClick={actions.onEdit}>{editing ? 'Editing…' : 'Edit'}</button>
              <button className="btn sm" disabled={busy} onClick={actions.onDiscard} title="Delete this draft">Discard</button>
            </>
          ) : (
            <>
              {manifest.workload === 'http_load'
                ? <button className="btn sm primary" disabled={busy} onClick={actions.onRunSeries}>Run series</button>
                : <button className="btn sm primary" disabled={busy} onClick={actions.onStartRun}>Start run</button>}
              <button className="btn sm" disabled={busy} onClick={actions.onDuplicate}
                title="Start a new draft from this manifest's content">Duplicate as draft</button>
            </>
          )}
        </div>
      )}
    </div>
  )
}

export function PlanDetailPage() {
  const confirm = useConfirm()
  const { projectId = '', planId = '' } = useParams()
  const navigate = useNavigate()
  const [searchParams, setSearchParams] = useSearchParams()
  const editorRef = useRef<HTMLDivElement>(null)
  // The draft being edited in place, or null when the editor drafts a new manifest.
  const [editing, setEditing] = useState<{ id: number; revision: number } | null>(null)
  // Bumped on every reload, so the runs table re-fetches its current page.
  const [reloads, setReloads] = useState(0)
  // The runs table's filters, owned here so the figures above and the PDF use the same runs.
  const [filters, setFilters] = useState<Filters>(NO_FILTERS)
  const [runsPage, setRunsPage] = useState<RunsPage | null>(null)
  const [projectName, setProjectName] = useState<string | null>(null)
  const [plan, setPlan] = useState<Plan | null>(null)
  const [error, setError] = useState<string | null>(null)
  const [busy, setBusy] = useState(false)
  const [content, setContent] = useState(STARTER_CONTENT)
  const [source, setSource] = useState<MethodKey>('utilization_tdp')
  // The HTTP load test form (its manifest is generated from it).
  const [hosts, setHosts] = useState<DeviceHost[]>([])
  const [images, setImages] = useState<ContainerImage[]>([])
  const [loadDraft, setLoadDraft] = useState<LoadTestDraft>(() => defaultDraft())
  const [windowS, setWindowS] = useState(5)
  const [tdpW, setTdpW] = useState(28)
  const [workers, setWorkers] = useState(2)

  const reportError = useCallback((err: unknown, fallback: string) => {
    if (err instanceof ApiError) {
      // A refused manifest lists each failing field: "/measurement/instruments/0/config/tdp_w: ...".
      const details = (err.body as { errors?: { path: string; message: string }[] } | null)?.errors
      setError(details?.length
        ? `${fallback} ${details.map((d) => `${d.path || '(document)'}: ${d.message}`).join(' · ')}`
        : `${fallback} (${err.message})`)
    } else {
      setError(fallback)
    }
  }, [])

  const load = useCallback(async () => {
    try {
      const r = await api.plan(projectId, planId)
      setPlan(r.plan)
      setReloads((n) => n + 1)
    } catch (e) {
      reportError(e, 'Could not load plan.')
    }
  }, [projectId, planId, reportError])

  const [reporting, setReporting] = useState(false)
  async function downloadReport() {
    setReporting(true); setError(null)
    try {
      saveFile(await api.planReport(projectId, planId, filtersToQuery(filters)))
    } catch (e) { reportError(e, 'Could not create the PDF report.') } finally { setReporting(false) }
  }

  // One page of the plan's runs (all its manifests), filtered and sorted on the server.
  const fetchRuns = useCallback((query: RunsQuery) => api.planRunsPage(projectId, planId, query), [projectId, planId])

  // Load a manifest's content into the editor: to edit a draft in place, or to
  // start a new draft from it (?edit=<id> / ?duplicate=<id> from the manifest page).
  const openInEditor = useCallback(async (manifestId: number, mode: 'edit' | 'duplicate') => {
    try {
      const m = await api.manifest(projectId, manifestId)
      setError(null)
      setContent(JSON.stringify(m.manifest.content, null, 2))
      // A load test opens in its form; anything else in the JSON editor.
      const draft = manifestToDraft(m.manifest.content)
      if (draft) {
        setSource('http_load')
        setLoadDraft(draft)
      } else if (source === 'http_load') {
        setSource('utilization_tdp')
      }
      setEditing(mode === 'edit' ? { id: m.manifest.id, revision: m.manifest.revision } : null)
      editorRef.current?.scrollIntoView({ behavior: 'smooth', block: 'start' })
    } catch (e) { reportError(e, 'Could not load manifest.') }
  }, [projectId, reportError, source])

  useEffect(() => {
    const editId = searchParams.get('edit')
    const duplicateId = searchParams.get('duplicate')
    if (!editId && !duplicateId) return
    openInEditor(Number(editId ?? duplicateId), editId ? 'edit' : 'duplicate')
      .then(() => setSearchParams({}, { replace: true }))
  }, [searchParams, setSearchParams, openInEditor])

  useEffect(() => {
    api.project(projectId).then((r) => setProjectName(r.project.name)).catch(() => {})
    api.devices().then((r) => setHosts(r.hosts)).catch(() => {})
    api.images(projectId).then((r) => setImages(r.images)).catch(() => {})
    load()
  }, [projectId, load])

  // Machines a load test can deploy its service on: hosts with an active device agent token.
  const machines = hosts.filter((h) => h.state !== 'retired' && (h.agent?.tokens ?? []).some((t) => !t.revoked_at))
    .map((h) => ({ resourceId: h.resource_id, name: machineName(h), ip: h.agent?.info.ip ?? null, online: !!h.agent?.online }))
  // Available channels to measure with, for the HTTP load template.
  const channels = hosts.flatMap((h) => h.instruments.flatMap((i) => i.channels
    .filter((c) => c.state === 'available')
    .map((c) => ({ channel: c.resource_id, host: h.resource_id, kind: instrumentKind(i.model, i.driver), model: i.model,
      agent: h.agent?.last_seen_at ? (h.agent.online ? 'online' as const : 'offline' as const) : undefined }))))
  // The form's draft, defaulting the measuring channel to an energy instrument
  // (RAPL, INA260) over a utilization estimate when one is available.
  const preferred = channels.find((c) => c.kind !== 'utilization_tdp') ?? channels[0]
  const effectiveDraft: LoadTestDraft = loadDraft.channel || !preferred ? loadDraft
    : { ...loadDraft, channel: preferred.channel, collectorHost: preferred.host, instrumentKind: preferred.kind }
  const loadErrors = validateDraft(effectiveDraft)
  const loadValid = Object.keys(loadErrors).length === 0
  const loadContent = loadValid ? JSON.stringify(draftToManifest(effectiveDraft), null, 2) : null

  function generate() {
    setContent(buildManifest(source as EstimatorKey, windowS, tdpW, workers))
  }

  async function act(fn: () => Promise<unknown>, fallback: string) {
    setBusy(true); setError(null)
    try { await fn(); await load() } catch (e) { reportError(e, fallback) } finally { setBusy(false) }
  }

  async function runSeries(manifestId: number) {
    setBusy(true); setError(null)
    try {
      await api.startSeries(projectId, manifestId)
      navigate(`/projects/${projectId}/manifests/${manifestId}`)
    } catch (e) { reportError(e, 'Could not start the series.') } finally { setBusy(false) }
  }

  async function startRun(manifestId: number) {
    setBusy(true); setError(null)
    try {
      const r = await api.startRun(projectId, manifestId)
      navigate(`/projects/${projectId}/runs/${r.run.public_id}`)
    } catch (e) { reportError(e, 'Could not start run.') } finally { setBusy(false) }
  }

  async function submitManifest(e: FormEvent) {
    e.preventDefault()
    if (!plan) return
    if (source === 'http_load' && !loadContent) { setError('Fix the highlighted fields in the load test first.'); return }
    let parsed: unknown
    try { parsed = JSON.parse(source === 'http_load' ? (loadContent as string) : content) } catch { setError('Manifest content is not valid JSON.'); return }
    if (editing) {
      await act(() => api.updateManifest(projectId, editing.id, parsed), `Could not save draft #${editing.revision}.`)
      setEditing(null)
    } else {
      await act(() => api.createManifest(projectId, plan.id, '0.1.0', parsed), 'Could not submit manifest.')
    }
  }

  function cancelEdit() {
    setEditing(null)
    setContent(STARTER_CONTENT)
    setLoadDraft(defaultDraft())
  }

  async function discard(m: PlanManifestSummary) {
    if (!(await confirm({ title: `Discard draft manifest #${m.revision}?`, message: 'The draft is deleted. This cannot be undone.', confirmLabel: 'Discard draft', tone: 'danger' }))) return
    if (editing?.id === m.id) cancelEdit()
    await act(() => api.discardManifest(projectId, m.id), `Could not discard draft #${m.revision}.`)
  }

  const manifests = [...(plan?.manifests ?? [])].sort((a, b) => b.revision - a.revision)
  const all = manifests.map((m) => m.activity).filter((a) => a !== undefined)
  const outcomes = all.reduce((acc, a) => ({
    valid: acc.valid + a.outcomes.valid, partial: acc.partial + a.outcomes.partial, failed: acc.failed + a.outcomes.failed,
  }), { valid: 0, partial: 0, failed: 0 })
  const filtered = isFiltered(filters)
  const fc = filtered ? runsPage?.outcome_counts : undefined
  if (fc) Object.assign(outcomes, { valid: fc.valid, partial: fc.partial, failed: fc.failed })
  const withResult = outcomes.valid + outcomes.partial + outcomes.failed
  const filterText = describeFilters(filters, runsPage?.series_options ?? [])
  const pa = plan?.activity
  const status = activityStatus(pa)

  return (
    <>
    <Breadcrumb trail={[
      { label: 'Projects', to: '/projects' },
      { label: projectName ?? 'Project', to: `/projects/${projectId}` },
      { label: plan?.title ?? 'Plan' },
    ]} />
    <div className="page">
      <div className="page-head">
        <div className="row page-head-text" style={{ gap: 10 }}>
          {pa && <StatusDot variant={status.variant} label={status.label} />}
          <h1 className="page-title" style={{ margin: 0 }}>{plan?.title ?? 'Plan'}</h1>
        </div>
        {plan && (
          <div className="page-actions">
            <button className="btn" disabled={reporting} onClick={downloadReport}
              title="A VerdeFlow PDF report: every manifest's setup, request ranking, and runs">
              {reporting ? 'Creating PDF…' : 'Download PDF'}
            </button>
          </div>
        )}
      </div>
      <p className="page-sub">
        {plan && <>Owned by {plan.created_by ?? 'project maintainers'} · created {new Date(plan.created_at).toLocaleDateString()}</>}
        {pa && <> · {status.label}{pa.last_run_at && pa.active_runs === 0 ? ` ${ago(pa.last_run_at)}` : ''}</>}
      </p>
      {error && <div className="banner">{error}</div>}

      {filtered && (
        <div className="banner filter-banner">
          Showing only runs matching <strong>{filterText}</strong>. The figures below, the runs table and the PDF report use these runs.
          <button type="button" className="link-button" onClick={() => setFilters(NO_FILTERS)}>Show all runs</button>
        </div>
      )}
      {pa && (
        <div className="metric-grid" style={{ marginBottom: 16 }}>
          <Metric label="Manifests" value={pa.manifests} sub={`${pa.accepted_manifests} accepted · ${pa.manifests - pa.accepted_manifests} draft`} />
          <Metric label="Runs" value={filtered && runsPage ? runsPage.pagination.total : pa.runs}
            sub={filtered && runsPage ? `of ${pa.runs} (filtered)` : pa.active_runs > 0 ? `${pa.active_runs} in progress` : 'none in progress'} />
          <Metric label="Valid results" value={outcomes.valid}
            sub={withResult > 0 ? `${outcomes.partial} partial · ${outcomes.failed} failed` : 'no results yet'} />
          <Metric label="Valid rate" value={withResult > 0 ? `${Math.round((outcomes.valid / withResult) * 100)}%` : '—'}
            sub={withResult > 0 ? `of ${withResult} result${withResult === 1 ? '' : 's'}` : undefined} />
        </div>
      )}

      <div className="grid-head">
        <div className="section-title" style={{ margin: 0 }}>Manifests</div>
        {manifests.length > 0 && <StatusLegend items={RUN_ACTIVITY_LEGEND} />}
      </div>
      {plan && manifests.length === 0 && (
        <div className="card"><p className="muted tiny" style={{ margin: 0 }}>No manifests yet.{plan.can_write ? ' Draft one below.' : ''}</p></div>
      )}
      {manifests.length > 0 && (
        <div className="card-grid">
          {manifests.map((m) => (
            <ManifestCard key={m.id} projectId={projectId} manifest={m} canWrite={!!plan?.can_write} busy={busy}
              editing={editing?.id === m.id}
              actions={{
                onAccept: () => act(() => api.acceptManifest(projectId, m.id), 'Could not accept manifest.'),
                onStartRun: () => startRun(m.id),
                onRunSeries: () => runSeries(m.id),
                onEdit: () => openInEditor(m.id, 'edit'),
                onDiscard: () => discard(m),
                onDuplicate: () => openInEditor(m.id, 'duplicate'),
              }} />
          ))}
        </div>
      )}
      <p className="muted tiny" style={{ marginTop: -6 }}>
        Mean energy uses valid loaded runs only (not baselines or warm-up runs). Compare manifests with care: each may measure a different instrument or window.
      </p>

      <RunsTable projectId={projectId} fetchPage={fetchRuns} showManifest refreshKey={reloads}
        filters={filters} onFiltersChange={setFilters} onPage={setRunsPage}
        loadTest={(plan?.manifests ?? []).some((m) => m.workload === 'http_load')}
        emptyText="No runs yet. Accept a manifest, then start a run." />

      {plan && (plan.can_write ? (
        <div className="card" ref={editorRef}>
          <div className="spread">
            <div className="section-title">{editing ? `Editing draft manifest #${editing.revision}` : 'New draft manifest'}</div>
            {editing && <button className="btn sm" type="button" onClick={cancelEdit}>Cancel editing</button>}
          </div>
          <div className="card" style={{ background: 'var(--bg-secondary)', marginBottom: 12 }}>
            <div className="section-title">Measurement method</div>
            <div className="row" style={{ flexWrap: 'wrap', alignItems: 'flex-end', gap: 12 }}>
              <div className="field" style={{ margin: 0 }}>
                <label>Method</label>
                <Select<MethodKey> ariaLabel="Method" value={source} onChange={setSource} style={{ width: 260 }}
                  options={METHODS.map((e) => ({ value: e.key, label: e.label }))} />
              </div>
              {source !== 'http_load' && (
                <div className="field" style={{ margin: 0 }}>
                  <label>Window (s)</label>
                  <input className="input" type="number" min={1} value={windowS}
                    onChange={(e) => setWindowS(Number(e.target.value))} style={{ maxWidth: 100 }} />
                </div>
              )}
              {source === 'utilization_tdp' && (
                <>
                  <div className="field" style={{ margin: 0 }}>
                    <label>Package TDP (W)</label>
                    <input className="input" type="number" min={1} value={tdpW}
                      onChange={(e) => setTdpW(Number(e.target.value))} style={{ maxWidth: 110 }} />
                  </div>
                  <div className="field" style={{ margin: 0 }}>
                    <label>Load workers</label>
                    <input className="input" type="number" min={0} value={workers}
                      onChange={(e) => setWorkers(Number(e.target.value))} style={{ maxWidth: 110 }} />
                  </div>
                </>
              )}
              {source !== 'http_load' && <button type="button" className="btn" onClick={generate}>Generate manifest</button>}
            </div>
            <p className="muted tiny" style={{ marginTop: 8, marginBottom: 0 }}>
              {METHODS.find((e) => e.key === source)?.hint}
            </p>
            {source === 'http_load' && (
              <LoadTestForm draft={effectiveDraft} onChange={setLoadDraft} channels={channels} errors={loadErrors}
                images={images} machines={machines}
                loadTags={(image) => api.imageTags(projectId, image.id).then((r) => r.tags)} />
            )}
          </div>
          <form onSubmit={submitManifest} className="stack">
            {source === 'http_load' ? (
              <details className="manifest-preview">
                <summary className="muted tiny">
                  {loadValid ? 'Manifest JSON (generated from the form; read-only)' : `Manifest JSON: fix ${Object.keys(loadErrors).length} field${Object.keys(loadErrors).length === 1 ? '' : 's'} above first`}
                </summary>
                {loadContent && <pre className="input" style={{ whiteSpace: 'pre-wrap', marginTop: 8, maxHeight: 360, overflow: 'auto' }}>{loadContent}</pre>}
              </details>
            ) : (
              <div className="field" style={{ margin: 0 }}>
                <label>Manifest (JSON, schema v0.1.0)</label>
                <textarea className="input" value={content} onChange={(e) => setContent(e.target.value)} spellCheck={false} />
              </div>
            )}
            <button className="btn primary" type="submit" disabled={busy || (source === 'http_load' && !loadValid)}>
              {editing ? `Save draft #${editing.revision}` : 'Submit draft manifest'}
            </button>
          </form>
        </div>
      ) : (
        <p className="muted tiny">
          Only {plan.created_by ?? 'project maintainers'}{plan.created_by ? ' and project maintainers' : ''} can change this plan. You can open its manifests and runs.
        </p>
      ))}
    </div>
    </>
  )
}
