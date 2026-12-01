import { useCallback, useEffect, useState, type FormEvent } from 'react'
import { Link, useNavigate, useParams } from 'react-router-dom'
import { api, ApiError } from '../api/client'
import type { Plan, PlanManifestSummary } from '../api/types'
import { Breadcrumb } from '../components/Breadcrumb'
import { activityStatus, RUN_ACTIVITY_LEGEND } from '../components/status'
import { StatusDot } from '../components/StatusDot'
import { StatusLegend } from '../components/StatusLegend'
import { StatusPill } from '../components/StatusPill'
import { ago, energyLabel } from '../format'
import { buildManifest, ESTIMATORS, STARTER_CONTENT, type EstimatorKey } from '../manifestTemplates'

function Metric({ label, value, sub }: { label: string; value: string | number; sub?: string }) {
  return (
    <div className="metric">
      <div className="key">{label}</div>
      <div className="val">{value}</div>
      {sub && <div className="sub">{sub}</div>}
    </div>
  )
}

function ManifestCard({ projectId, manifest, canWrite, busy, onAccept, onStartRun }: {
  projectId: string
  manifest: PlanManifestSummary
  canWrite: boolean
  busy: boolean
  onAccept: () => void
  onStartRun: () => void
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
        {canWrite && (manifest.state === 'draft'
          ? <button className="btn sm" disabled={busy} onClick={onAccept}>Accept</button>
          : <button className="btn sm primary" disabled={busy} onClick={onStartRun}>Start run</button>)}
      </div>
    </div>
  )
}

export function PlanDetailPage() {
  const { projectId = '', planId = '' } = useParams()
  const navigate = useNavigate()
  const [projectName, setProjectName] = useState<string | null>(null)
  const [plan, setPlan] = useState<Plan | null>(null)
  const [error, setError] = useState<string | null>(null)
  const [busy, setBusy] = useState(false)
  const [content, setContent] = useState(STARTER_CONTENT)
  const [source, setSource] = useState<EstimatorKey>('utilization_tdp')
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
    } catch (e) {
      reportError(e, 'Could not load plan.')
    }
  }, [projectId, planId, reportError])

  useEffect(() => {
    api.project(projectId).then((r) => setProjectName(r.project.name)).catch(() => {})
    load()
  }, [projectId, load])

  async function act(fn: () => Promise<unknown>, fallback: string) {
    setBusy(true); setError(null)
    try { await fn(); await load() } catch (e) { reportError(e, fallback) } finally { setBusy(false) }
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
    await act(() => api.createManifest(projectId, plan.id, '0.1.0', parsed), 'Could not submit manifest.')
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
              onAccept={() => act(() => api.acceptManifest(projectId, m.id), 'Could not accept manifest.')}
              onStartRun={() => startRun(m.id)} />
          ))}
        </div>
      )}
      <p className="muted tiny" style={{ marginTop: -6 }}>
        Mean energy uses valid results only. Compare manifests with care: each may measure a different instrument or window.
      </p>

      {plan && (plan.can_write ? (
        <div className="card">
          <div className="section-title">New draft manifest</div>
          <div className="card" style={{ background: 'var(--bg-secondary)', marginBottom: 12 }}>
            <div className="section-title">Measurement method</div>
            <div className="row" style={{ flexWrap: 'wrap', alignItems: 'flex-end', gap: 12 }}>
              <div className="field" style={{ margin: 0 }}>
                <label>Estimator</label>
                <select className="input" value={source} onChange={(e) => setSource(e.target.value as EstimatorKey)} style={{ minWidth: 220 }}>
                  {ESTIMATORS.map((e) => <option key={e.key} value={e.key}>{e.label}</option>)}
                </select>
              </div>
              <div className="field" style={{ margin: 0 }}>
                <label>Window (s)</label>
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
              <button type="button" className="btn" onClick={() => setContent(buildManifest(source, windowS, tdpW, workers))}>
                Generate manifest
              </button>
            </div>
            <p className="muted tiny" style={{ marginTop: 8, marginBottom: 0 }}>
              {ESTIMATORS.find((e) => e.key === source)?.hint}
            </p>
          </div>
          <form onSubmit={submitManifest} className="stack">
            <div className="field" style={{ margin: 0 }}>
              <label>Manifest (JSON, schema v0.1.0)</label>
              <textarea className="input" value={content} onChange={(e) => setContent(e.target.value)} spellCheck={false} />
            </div>
            <button className="btn" type="submit" disabled={busy}>Submit draft manifest</button>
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
