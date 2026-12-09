import { useCallback, useEffect, useState, type FormEvent } from 'react'
import { Link, Navigate, useNavigate, useParams, useSearchParams } from 'react-router-dom'
import { api, ApiError } from '../api/client'
import type { Plan, Project } from '../api/types'
import { Breadcrumb } from '../components/Breadcrumb'
import { activityStatus, RUN_ACTIVITY_LEGEND } from '../components/status'
import { StatusDot } from '../components/StatusDot'
import { StatusLegend } from '../components/StatusLegend'
import { ago } from '../format'
import { roleLabel } from '../roles'
import { SeriesQueueCard } from '../components/SeriesQueueCard'

function PlanCard({ projectId, plan }: { projectId: string; plan: Plan }) {
  const a = plan.activity
  const status = activityStatus(a)
  return (
    <Link to={`/projects/${projectId}/plans/${plan.id}`} className="card link-card">
      <div className="card-head">
        <StatusDot variant={status.variant} label={status.label} />
        <span className="title">{plan.title}</span>
      </div>
      {a && (
        <div className="card-stats">
          <span title={`${a.accepted_manifests} accepted`}><strong>{a.manifests}</strong> manifest{a.manifests === 1 ? '' : 's'}</span>
          <span><strong>{a.runs}</strong> run{a.runs === 1 ? '' : 's'}</span>
        </div>
      )}
      <div className="card-foot">
        {status.label}{a?.last_run_at && a.active_runs === 0 ? ` · ${ago(a.last_run_at)}` : ''}
        {' · '}{plan.created_by ?? 'maintainers'}
      </div>
    </Link>
  )
}

export function ProjectDetailPage() {
  const { projectId = '' } = useParams()
  const navigate = useNavigate()
  const [searchParams] = useSearchParams()
  const [project, setProject] = useState<Project | null>(null)
  const [plans, setPlans] = useState<Plan[] | null>(null)
  const [error, setError] = useState<string | null>(null)
  const [newPlanTitle, setNewPlanTitle] = useState('')
  const [busy, setBusy] = useState(false)

  const reportError = useCallback((err: unknown, fallback: string) => {
    setError(err instanceof ApiError ? `${fallback} (${err.message})` : fallback)
  }, [])

  useEffect(() => {
    api.project(projectId).then((r) => setProject(r.project)).catch((e) => reportError(e, 'Could not load project.'))
    api.plans(projectId).then((r) => setPlans(r.plans)).catch((e) => reportError(e, 'Could not load plans.'))
  }, [projectId, reportError])

  async function createPlan(e: FormEvent) {
    e.preventDefault()
    if (!newPlanTitle.trim()) return
    setBusy(true); setError(null)
    try {
      const r = await api.createPlan(projectId, newPlanTitle.trim())
      navigate(`/projects/${projectId}/plans/${r.plan.id}`)
    } catch (e) { reportError(e, 'Could not create plan.') } finally { setBusy(false) }
  }

  // Older links opened a plan inline (?plan=<id>); plans now have their own page.
  const planParam = searchParams.get('plan')
  if (planParam) return <Navigate to={`/projects/${projectId}/plans/${planParam}`} replace />

  return (
    <>
    <Breadcrumb trail={[{ label: 'Projects', to: '/projects' }, { label: project?.name ?? 'Project' }]} />
    <div className="page">
      <div className="spread">
        <h1 className="page-title">{project?.name ?? 'Project'}</h1>
        <div className="row" style={{ gap: 8, alignItems: 'center' }}>
          {project && <span className="pill info">{roleLabel(project.role)}</span>}
          <Link className="btn" to={`/projects/${projectId}/images`} title="Container images and registry logins">Images</Link>
          {project?.can_manage_members && <Link className="btn" to={`/projects/${projectId}/members`}>Members</Link>}
        </div>
      </div>
      <p className="page-sub">Plans hold versioned manifests. An accepted manifest is immutable and can be run.</p>
      {error && <div className="banner">{error}</div>}

      <SeriesQueueCard projectId={projectId} />

      <div className="card">
        <form className="row" onSubmit={createPlan} style={{ gap: 8 }}>
          <input className="input" placeholder="New plan title" value={newPlanTitle}
            onChange={(e) => setNewPlanTitle(e.target.value)} style={{ maxWidth: 320 }} />
          <button className="btn primary" type="submit" disabled={busy || !newPlanTitle.trim()}>Create plan</button>
        </form>
      </div>

      {plans === null ? (
        <div className="card"><div className="center-note">Loading…</div></div>
      ) : plans.length === 0 ? (
        <div className="card"><div className="center-note">No plans yet.</div></div>
      ) : (
        <>
          <div className="grid-head">
            <div className="section-title" style={{ margin: 0 }}>Plans</div>
            <StatusLegend items={RUN_ACTIVITY_LEGEND} />
          </div>
          <div className="card-grid">
            {plans.map((p) => <PlanCard key={p.id} projectId={projectId} plan={p} />)}
          </div>
        </>
      )}
    </div>
    </>
  )
}
