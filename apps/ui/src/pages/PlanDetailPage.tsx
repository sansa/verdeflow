import { useCallback, useEffect, useRef, useState, type FormEvent } from 'react'
import { Link, useNavigate, useParams, useSearchParams } from 'react-router-dom'
import { api, ApiError } from '../api/client'
import type { DeviceHost, Plan, PlanManifestSummary, RunSummary } from '../api/types'
import { Breadcrumb } from '../components/Breadcrumb'
import { activityStatus, RUN_ACTIVITY_LEGEND } from '../components/status'
import { StatusDot } from '../components/StatusDot'
import { StatusLegend } from '../components/StatusLegend'
import { RunsTable } from '../components/RunsTable'
import { StatusPill } from '../components/StatusPill'
import { ago, energyLabel } from '../format'
import { buildHttpLoadManifest, buildManifest, ESTIMATORS, STARTER_CONTENT, type EstimatorKey } from '../manifestTemplates'
import { Select } from '../components/Select'
import { useConfirm } from '../components/confirm'

type MethodKey = EstimatorKey | 'http_load'

const METHODS: { key: MethodKey; label: string; hint: string }[] = [
  ...ESTIMATORS,
  { key: 'http_load', label: 'HTTP load test (coordinated)',
    hint: 'The load generator sends a request mix to a running service for the window, after a warm-up; the collector measures the chosen channel. Edit the requests (method, path, body, headers, weight) in the JSON. With an idle baseline each repetition is paired with a no-load run, so net energy per request is reported. Run it with "Run series" on the manifest.' },
]

/** The instrument plugin for a commissioned channel, from its instrument. */
function instrumentKind(model: string, driver: string | null): string {
  if (driver === 'ina260') return 'ina260'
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
            <span title={`Mean over ${a.valid_n} valid result${a.valid_n === 1 ? '' : 's'}; partial and failed results are excluded`}>
              Mean energy <strong>{energyLabel(a.mean_energy_j)}</strong>
              {a.sd_energy_j !== null && <> ± {energyLabel(a.sd_energy_j)}</>}
            </span>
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
  const [runs, setRuns] = useState<(RunSummary & { revision: number })[]>([])
  const [projectName, setProjectName] = useState<string | null>(null)
  const [plan, setPlan] = useState<Plan | null>(null)
  const [error, setError] = useState<string | null>(null)
  const [busy, setBusy] = useState(false)
  const [content, setContent] = useState(STARTER_CONTENT)
  const [source, setSource] = useState<MethodKey>('utilization_tdp')
  // HTTP load test template fields.
  const [hosts, setHosts] = useState<DeviceHost[]>([])
  const [targetUrl, setTargetUrl] = useState('http://127.0.0.1:9966/petclinic')
  const [concurrency, setConcurrency] = useState(8)
  const [warmupS, setWarmupS] = useState(30)
  const [repetitions, setRepetitions] = useState(3)
  const [baseline, setBaseline] = useState<'idle' | 'none'>('idle')
  const [channel, setChannel] = useState('')
  const [targetId, setTargetId] = useState('reg:host/service-under-test')
  const [loadGenId, setLoadGenId] = useState('reg:host/loadgen-local')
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
      // Every run of the plan, newest first, across its manifests.
      const withRuns = (r.plan.manifests ?? []).filter((m) => (m.activity?.runs ?? 0) > 0)
      const lists = await Promise.all(withRuns.map((m) =>
        api.runs(projectId, m.id).then((x) => x.runs.map((run) => ({ ...run, revision: m.revision })))))
      setRuns(lists.flat().sort((a, b) => b.created_at.localeCompare(a.created_at)))
    } catch (e) {
      reportError(e, 'Could not load plan.')
    }
  }, [projectId, planId, reportError])

  // Load a manifest's content into the editor: to edit a draft in place, or to
  // start a new draft from it (?edit=<id> / ?duplicate=<id> from the manifest page).
  const openInEditor = useCallback(async (manifestId: number, mode: 'edit' | 'duplicate') => {
    try {
      const m = await api.manifest(projectId, manifestId)
      setError(null)
      setContent(JSON.stringify(m.manifest.content, null, 2))
      setEditing(mode === 'edit' ? { id: m.manifest.id, revision: m.manifest.revision } : null)
      editorRef.current?.scrollIntoView({ behavior: 'smooth', block: 'start' })
    } catch (e) { reportError(e, 'Could not load manifest.') }
  }, [projectId, reportError])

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
    load()
  }, [projectId, load])

  // Available channels to measure with, for the HTTP load template.
  const channels = hosts.flatMap((h) => h.instruments.flatMap((i) => i.channels
    .filter((c) => c.state === 'available')
    .map((c) => ({ channel: c.resource_id, host: h.resource_id, kind: instrumentKind(i.model, i.driver), model: i.model }))))
  const chosen = channels.find((c) => c.channel === channel) ?? channels[0]

  function generate() {
    if (source === 'http_load') {
      if (!chosen) { setError('No available channel to measure with: commission one on the Devices page.'); return }
      setContent(buildHttpLoadManifest({
        targetUrl, concurrency, warmupS, windowS, repetitions, baseline: baseline === 'idle',
        channel: chosen.channel, collectorHost: chosen.host, instrumentKind: chosen.kind, target: targetId, loadGenerator: loadGenId,
      }))
    } else {
      setContent(buildManifest(source, windowS, tdpW, workers))
    }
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
    let parsed: unknown
    try { parsed = JSON.parse(content) } catch { setError('Manifest content is not valid JSON.'); return }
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
  const withResult = outcomes.valid + outcomes.partial + outcomes.failed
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
      <div className="row" style={{ gap: 10 }}>
        {pa && <StatusDot variant={status.variant} label={status.label} />}
        <h1 className="page-title" style={{ margin: 0 }}>{plan?.title ?? 'Plan'}</h1>
      </div>
      <p className="page-sub">
        {plan && <>Owned by {plan.created_by ?? 'project maintainers'} · created {new Date(plan.created_at).toLocaleDateString()}</>}
        {pa && <> · {status.label}{pa.last_run_at && pa.active_runs === 0 ? ` ${ago(pa.last_run_at)}` : ''}</>}
      </p>
      {error && <div className="banner">{error}</div>}

      {pa && (
        <div className="metric-grid" style={{ marginBottom: 16 }}>
          <Metric label="Manifests" value={pa.manifests} sub={`${pa.accepted_manifests} accepted · ${pa.manifests - pa.accepted_manifests} draft`} />
          <Metric label="Runs" value={pa.runs} sub={pa.active_runs > 0 ? `${pa.active_runs} in progress` : 'none in progress'} />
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
        Mean energy uses valid results only. Compare manifests with care: each may measure a different instrument or window.
      </p>

      <RunsTable projectId={projectId} runs={runs} showManifest emptyText="No runs yet. Accept a manifest, then start a run." />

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
              <div className="field" style={{ margin: 0 }}>
                <label>{source === 'http_load' ? 'Window = load period (s)' : 'Window (s)'}</label>
                <input className="input" type="number" min={1} value={windowS}
                  onChange={(e) => setWindowS(Number(e.target.value))} style={{ maxWidth: 100 }} />
              </div>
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
              {source === 'http_load' && (
                <>
                  <div className="field" style={{ margin: 0 }}>
                    <label>Warm-up (s)</label>
                    <input className="input" type="number" min={0} value={warmupS}
                      onChange={(e) => setWarmupS(Number(e.target.value))} style={{ maxWidth: 100 }} />
                  </div>
                  <div className="field" style={{ margin: 0 }}>
                    <label>Concurrency</label>
                    <input className="input" type="number" min={1} max={256} value={concurrency}
                      onChange={(e) => setConcurrency(Number(e.target.value))} style={{ maxWidth: 100 }} />
                  </div>
                  <div className="field" style={{ margin: 0 }}>
                    <label>Repetitions</label>
                    <input className="input" type="number" min={1} max={50} value={repetitions}
                      onChange={(e) => setRepetitions(Number(e.target.value))} style={{ maxWidth: 100 }} />
                  </div>
                  <div className="field" style={{ margin: 0 }}>
                    <label>Baseline</label>
                    <Select<'idle' | 'none'> ariaLabel="Baseline" value={baseline} onChange={setBaseline} style={{ width: 200 }}
                      options={[
                        { value: 'idle', label: 'Idle baseline per run', hint: 'Pairs each loaded run with a no-load run' },
                        { value: 'none', label: 'No baseline', hint: 'Gross energy only' },
                      ]} />
                  </div>
                  <div className="field" style={{ margin: 0, flexBasis: '100%' }}>
                    <label>Target URL (http only)</label>
                    <input className="input" value={targetUrl} onChange={(e) => setTargetUrl(e.target.value)} style={{ maxWidth: 420 }} />
                  </div>
                  <div className="field" style={{ margin: 0 }}>
                    <label>Measure with</label>
                    <Select ariaLabel="Measure with" value={chosen?.channel ?? ''} onChange={setChannel} placeholder="No available channel"
                      style={{ minWidth: 260 }}
                      options={channels.map((c) => ({ value: c.channel, label: c.channel.replace(/^reg:channel\//, ''), hint: `${c.model} on ${c.host.replace(/^reg:host\//, '')}` }))} />
                  </div>
                  <div className="field" style={{ margin: 0 }}>
                    <label>Service under test (id)</label>
                    <input className="input" value={targetId} onChange={(e) => setTargetId(e.target.value)} style={{ maxWidth: 240 }} />
                  </div>
                  <div className="field" style={{ margin: 0 }}>
                    <label>Load generator (id)</label>
                    <input className="input" value={loadGenId} onChange={(e) => setLoadGenId(e.target.value)} style={{ maxWidth: 240 }} />
                  </div>
                </>
              )}
              <button type="button" className="btn" onClick={generate}>Generate manifest</button>
            </div>
            <p className="muted tiny" style={{ marginTop: 8, marginBottom: 0 }}>
              {METHODS.find((e) => e.key === source)?.hint}
            </p>
          </div>
          <form onSubmit={submitManifest} className="stack">
            <div className="field" style={{ margin: 0 }}>
              <label>Manifest (JSON, schema v0.1.0)</label>
              <textarea className="input" value={content} onChange={(e) => setContent(e.target.value)} spellCheck={false} />
            </div>
            <button className="btn primary" type="submit" disabled={busy}>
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
