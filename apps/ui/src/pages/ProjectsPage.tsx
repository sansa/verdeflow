import { useEffect, useState, type FormEvent } from 'react'
import { Link, useNavigate } from 'react-router-dom'
import { api, ApiError } from '../api/client'
import type { Project } from '../api/types'
import { useAuth } from '../auth'
import { Breadcrumb } from '../components/Breadcrumb'
import { StatusDot } from '../components/StatusDot'
import { activityStatus, RUN_ACTIVITY_LEGEND } from '../components/status'
import { StatusLegend } from '../components/StatusLegend'
import { ago } from '../format'
import { roleLabel } from '../roles'

function plural(n: number, word: string) {
  return <><strong>{n}</strong> {word}{n === 1 ? '' : 's'}</>
}

function ProjectCard({ project }: { project: Project }) {
  const a = project.activity
  const status = activityStatus(a)
  return (
    <Link to={`/projects/${project.id}`} className="card link-card">
      <div className="card-head">
        <StatusDot variant={status.variant} label={status.label} />
        <span className="title">{project.name}</span>
        {project.role !== undefined && <span className="pill end">{roleLabel(project.role)}</span>}
      </div>
      {a && (
        <div className="card-stats">
          <span>{plural(a.plans, 'plan')}</span>
          <span>{plural(a.runs, 'run')}</span>
          <span>{plural(a.members, 'member')}</span>
        </div>
      )}
      <div className="card-foot">
        {status.label}{a?.last_run_at && a.active_runs === 0 ? ` · ${ago(a.last_run_at)}` : ''}
        {' · '}<code>{project.id.slice(0, 8)}</code>
      </div>
    </Link>
  )
}

export function ProjectsPage() {
  const { onUnauthorized } = useAuth()
  const [projects, setProjects] = useState<Project[] | null>(null)
  const [error, setError] = useState<string | null>(null)
  const [name, setName] = useState('')
  const [creating, setCreating] = useState(false)
  const navigate = useNavigate()

  async function create(e: FormEvent) {
    e.preventDefault()
    if (!name.trim()) return
    setCreating(true); setError(null)
    try {
      const r = await api.createProject(name.trim())
      navigate(`/projects/${r.project.id}`)
    } catch (err) {
      setError(err instanceof ApiError ? `Could not create project (${err.message}).` : 'Could not create project.')
    } finally { setCreating(false) }
  }

  useEffect(() => {
    api
      .projects()
      .then((r) => setProjects(r.projects))
      .catch((err) => {
        if (err instanceof ApiError && err.unauthorized) onUnauthorized()
        else setError('Could not load projects.')
      })
  }, [onUnauthorized])

  return (
    <>
    <Breadcrumb trail={[{ label: 'Projects' }]} />
    <div className="page">
      <h1 className="page-title">Projects</h1>
      <p className="page-sub">Every experiment belongs to a project.</p>
      {error && <div className="banner">{error}</div>}
      <div className="card">
        <form className="row" onSubmit={create} style={{ gap: 8 }}>
          <input className="input" placeholder="New project name" value={name}
            onChange={(e) => setName(e.target.value)} style={{ maxWidth: 320 }} />
          <button className="btn primary" type="submit" disabled={creating || !name.trim()}>Create project</button>
        </form>
        <p className="muted tiny" style={{ marginTop: 8, marginBottom: 0 }}>You become the project's maintainer and can add members.</p>
      </div>
      {projects === null ? (
        <div className="card"><div className="center-note">Loading…</div></div>
      ) : projects.length === 0 ? (
        <div className="card"><div className="center-note">No projects yet.</div></div>
      ) : (
        <>
          <StatusLegend items={RUN_ACTIVITY_LEGEND} />
          <div className="card-grid">
            {projects.map((p) => <ProjectCard key={p.id} project={p} />)}
          </div>
        </>
      )}
    </div>
    </>
  )
}
