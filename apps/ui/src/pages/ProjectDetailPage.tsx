import { useCallback, useEffect, useState, type FormEvent } from 'react'
import { useNavigate, useParams } from 'react-router-dom'
import { api, ApiError } from '../api/client'
import type { Plan, Project } from '../api/types'
import { Breadcrumb } from '../components/Breadcrumb'
import { StatusPill } from '../components/StatusPill'

const STARTER_CONTENT = `{
  "schema_version": "0.1.0",
  "source": { "repo": "https://github.com/example/app", "commit": "REPLACE_WITH_COMMIT" },
  "workload": { "kind": "http_load", "schema_version": "1.0.0", "config": { "target_url": "http://target:8000/", "concurrency": 8 } },
  "measurement": { "instruments": [] }
}`

export function ProjectDetailPage() {
  const { projectId = '' } = useParams()
  const navigate = useNavigate()
  const [project, setProject] = useState<Project | null>(null)
  const [plans, setPlans] = useState<Plan[]>([])
  const [selected, setSelected] = useState<Plan | null>(null)
  const [error, setError] = useState<string | null>(null)
  const [newPlanTitle, setNewPlanTitle] = useState('')
  const [content, setContent] = useState(STARTER_CONTENT)
  const [busy, setBusy] = useState(false)

  const reportError = useCallback((err: unknown, fallback: string) => {
    setError(err instanceof ApiError ? `${fallback} (${err.message})` : fallback)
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
      <h1 className="page-title">{project?.name ?? 'Project'}</h1>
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
            <thead><tr><th>Title</th><th>Created</th></tr></thead>
            <tbody>
              {plans.map((p) => (
                <tr key={p.id} className="clickable" onClick={() => selectPlan(p.id)}>
                  <td>{p.title} {selected?.id === p.id && <span className="muted tiny">· selected</span>}</td>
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
                  <tr key={m.id}>
                    <td>#{m.revision}</td>
                    <td><StatusPill state={m.state} /></td>
                    <td><code className="muted">{m.content_sha256.slice(0, 12)}</code></td>
                    <td style={{ textAlign: 'right' }}>
                      {m.state === 'draft'
                        ? <button className="btn sm" disabled={busy} onClick={() => accept(m.id)}>Accept</button>
                        : <button className="btn sm primary" disabled={busy} onClick={() => startRun(m.id)}>Start run</button>}
                    </td>
                  </tr>
                ))}
              </tbody>
            </table>
          )}
          <form onSubmit={submitManifest} className="stack">
            <div className="field" style={{ margin: 0 }}>
              <label>New draft manifest (JSON, schema v0.1.0)</label>
              <textarea className="input" value={content} onChange={(e) => setContent(e.target.value)} spellCheck={false} />
            </div>
            <button className="btn" type="submit" disabled={busy}>Submit draft manifest</button>
          </form>
        </div>
      )}
    </div>
    </>
  )
}
