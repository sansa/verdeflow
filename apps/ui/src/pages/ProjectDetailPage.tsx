import { useCallback, useEffect, useState, type FormEvent } from 'react'
import { Link, useNavigate, useParams, useSearchParams } from 'react-router-dom'
import { api, ApiError } from '../api/client'
import type { Plan, Project } from '../api/types'
import { Breadcrumb } from '../components/Breadcrumb'
import { StatusPill } from '../components/StatusPill'
import { roleLabel } from '../roles'

type EstimatorKey = 'simulated' | 'utilization_tdp' | 'rapl' | 'codecarbon'

// Software estimators the measure CLI implements. CodeCarbon is a heavy optional
// dependency on the measuring host; if it is not installed the run fails cleanly.
const ESTIMATORS: { key: EstimatorKey; label: string; hint: string }[] = [
  { key: 'utilization_tdp', label: 'CPU utilization × TDP', hint: 'Estimates power from process CPU load and a declared package TDP. Runs on any host.' },
  { key: 'rapl', label: 'Intel RAPL counter', hint: 'Reads the Intel RAPL energy_uj counter. Linux on Intel only.' },
  { key: 'codecarbon', label: 'CodeCarbon (host energy)', hint: 'CodeCarbon host energy model (CPU+RAM+GPU). Requires the codecarbon package on the measuring host.' },
  { key: 'simulated', label: 'Simulated', hint: 'Synthetic constant-power trace. For wiring and demos — not a real measurement.' },
]

function buildManifest(source: EstimatorKey, windowS: number, tdpW: number, workers: number): string {
  // Each instrument names its plugin schema version; the server validates the
  // config against it (#105).
  const instrument: Record<string, unknown> =
    source === 'utilization_tdp' ? { kind: 'utilization_tdp', schema_version: '1.0.0', config: { tdp_w: tdpW, workers } }
    : source === 'rapl' ? { kind: 'rapl', schema_version: '1.1.0', config: { zone_path: '/sys/class/powercap/intel-rapl:0' } }
    : source === 'codecarbon' ? { kind: 'codecarbon', schema_version: '1.0.0', config: { country_iso_code: 'USA' } }
    : { kind: 'simulated', schema_version: '1.0.0', config: { power_w: 12 } }
  return JSON.stringify({
    schema_version: '0.1.0',
    method: { measurement_window_s: windowS },
    measurement: { instruments: [instrument] },
  }, null, 2)
}

const STARTER_CONTENT = buildManifest('utilization_tdp', 5, 28, 2)

export function ProjectDetailPage() {
  const { projectId = '' } = useParams()
  const navigate = useNavigate()
  const [searchParams] = useSearchParams()
  const planParam = searchParams.get('plan')
  const [project, setProject] = useState<Project | null>(null)
  const [plans, setPlans] = useState<Plan[]>([])
  const [selected, setSelected] = useState<Plan | null>(null)
  const [error, setError] = useState<string | null>(null)
  const [newPlanTitle, setNewPlanTitle] = useState('')
  const [content, setContent] = useState(STARTER_CONTENT)
  const [busy, setBusy] = useState(false)
  const [source, setSource] = useState<EstimatorKey>('utilization_tdp')
  const [windowS, setWindowS] = useState(5)
  const [tdpW, setTdpW] = useState(28)
  const [workers, setWorkers] = useState(2)

  const applyTemplate = useCallback(() => {
    setContent(buildManifest(source, windowS, tdpW, workers))
  }, [source, windowS, tdpW, workers])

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

  const loadPlans = useCallback(async () => {
    const r = await api.plans(projectId)
    setPlans(r.plans)
  }, [projectId])

  useEffect(() => {
    api.project(projectId).then((r) => setProject(r.project)).catch((e) => reportError(e, 'Could not load project.'))
    loadPlans().catch((e) => reportError(e, 'Could not load plans.'))
  }, [projectId, loadPlans, reportError])

  const selectPlan = useCallback(async (planId: string) => {
    setError(null)
    try {
      const r = await api.plan(projectId, planId)
      setSelected(r.plan)
    } catch (e) {
      reportError(e, 'Could not load plan.')
    }
  }, [projectId, reportError])

  // Reopen a plan when navigating back to it (?plan=<id>, from a manifest page).
  useEffect(() => {
    if (planParam) selectPlan(planParam)
  }, [planParam, selectPlan])

  async function createPlan(e: FormEvent) {
    e.preventDefault()
    if (!newPlanTitle.trim()) return
    setBusy(true); setError(null)
    try {
      const r = await api.createPlan(projectId, newPlanTitle.trim())
      setNewPlanTitle('')
      await loadPlans()
      await selectPlan(r.plan.id)
    } catch (e) { reportError(e, 'Could not create plan.') } finally { setBusy(false) }
  }

  async function submitManifest(e: FormEvent) {
    e.preventDefault()
    if (!selected) return
    let parsed: unknown
    try { parsed = JSON.parse(content) } catch { setError('Manifest content is not valid JSON.'); return }
    setBusy(true); setError(null)
    try {
      await api.createManifest(projectId, selected.id, '0.1.0', parsed)
      await selectPlan(selected.id)
    } catch (e) { reportError(e, 'Could not submit manifest.') } finally { setBusy(false) }
  }

  async function accept(manifestId: number) {
    setBusy(true); setError(null)
    try { await api.acceptManifest(projectId, manifestId); if (selected) await selectPlan(selected.id) }
    catch (e) { reportError(e, 'Could not accept manifest.') } finally { setBusy(false) }
  }

  async function startRun(manifestId: number) {
    setBusy(true); setError(null)
    try {
      const r = await api.startRun(projectId, manifestId)
      navigate(`/projects/${projectId}/runs/${r.run.public_id}`)
    } catch (e) { reportError(e, 'Could not start run.') } finally { setBusy(false) }
  }

  return (
    <>
    <Breadcrumb trail={[{ label: 'Projects', to: '/projects' }, { label: project?.name ?? 'Project' }]} />
    <div className="page">
      <div className="spread">
        <h1 className="page-title">{project?.name ?? 'Project'}</h1>
        <div className="row" style={{ gap: 8, alignItems: 'center' }}>
          {project && <span className="pill info">{roleLabel(project.role)}</span>}
          {project?.can_manage_members && <Link className="btn" to={`/projects/${projectId}/members`}>Members</Link>}
        </div>
      </div>
      <p className="page-sub">Plans hold versioned manifests. An accepted manifest is immutable and can be run.</p>
      {error && <div className="banner">{error}</div>}

      <div className="card">
        <div className="section-title">Plans</div>
        <form className="row" onSubmit={createPlan} style={{ marginBottom: 12 }}>
          <input className="input" placeholder="New plan title" value={newPlanTitle}
            onChange={(e) => setNewPlanTitle(e.target.value)} style={{ maxWidth: 280 }} />
          <button className="btn" type="submit" disabled={busy}>Create plan</button>
        </form>
        {plans.length === 0 ? <p className="muted tiny">No plans yet.</p> : (
          <table className="table">
            <thead><tr><th>Title</th><th>Owner</th><th>Created</th></tr></thead>
            <tbody>
              {plans.map((p) => (
                <tr key={p.id} className="clickable" onClick={() => selectPlan(p.id)}>
                  <td>{p.title} {selected?.id === p.id && <span className="muted tiny">· selected</span>}</td>
                  <td className="muted tiny">{p.created_by ?? 'maintainers'}</td>
                  <td className="muted tiny">{new Date(p.created_at).toLocaleString()}</td>
                </tr>
              ))}
            </tbody>
          </table>
        )}
      </div>

      {selected && (
        <div className="card">
          <div className="section-title">Manifests · {selected.title}</div>
          {(selected.manifests ?? []).length === 0 ? <p className="muted tiny">No manifests yet.</p> : (
            <table className="table" style={{ marginBottom: 12 }}>
              <thead><tr><th>Rev</th><th>State</th><th>Digest</th><th></th></tr></thead>
              <tbody>
                {(selected.manifests ?? []).map((m) => (
                  <tr key={m.id} className="clickable" title="Open manifest: runs and summary"
                    onClick={() => navigate(`/projects/${projectId}/manifests/${m.id}`)}>
                    <td>#{m.revision}</td>
                    <td><StatusPill state={m.state} /></td>
                    <td><code className="muted">{m.content_sha256.slice(0, 12)}</code></td>
                    <td style={{ textAlign: 'right' }} onClick={(e) => e.stopPropagation()}>
                      {selected.can_write && (m.state === 'draft'
                        ? <button className="btn sm" disabled={busy} onClick={() => accept(m.id)}>Accept</button>
                        : <button className="btn sm primary" disabled={busy} onClick={() => startRun(m.id)}>Start run</button>)}
                    </td>
                  </tr>
                ))}
              </tbody>
            </table>
          )}
          {selected.can_write ? (
          <>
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
              <button type="button" className="btn" onClick={applyTemplate}>Generate manifest</button>
            </div>
            <p className="muted tiny" style={{ marginTop: 8, marginBottom: 0 }}>
              {ESTIMATORS.find((e) => e.key === source)?.hint}
            </p>
          </div>
          <form onSubmit={submitManifest} className="stack">
            <div className="field" style={{ margin: 0 }}>
              <label>New draft manifest (JSON, schema v0.1.0)</label>
              <textarea className="input" value={content} onChange={(e) => setContent(e.target.value)} spellCheck={false} />
            </div>
            <button className="btn" type="submit" disabled={busy}>Submit draft manifest</button>
          </form>
          </>
          ) : (
            <p className="muted tiny" style={{ marginBottom: 0 }}>
              Only {selected.created_by ?? 'project maintainers'}{selected.created_by ? ' and project maintainers' : ''} can change this plan. You can open its manifests and runs.
            </p>
          )}
        </div>
      )}
    </div>
    </>
  )
}
