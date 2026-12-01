import { useEffect, useState, type FormEvent } from 'react'
import { Link, useNavigate } from 'react-router-dom'
import { api, ApiError } from '../api/client'
import type { Project } from '../api/types'
import { useAuth } from '../auth'
import { Breadcrumb } from '../components/Breadcrumb'
import { roleLabel } from '../roles'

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
      <div className="card" style={{ padding: 0 }}>
        {projects === null ? (
          <div className="center-note">Loading…</div>
        ) : projects.length === 0 ? (
          <div className="center-note">No projects yet.</div>
        ) : (
          <table className="table">
            <thead>
              <tr><th>Name</th><th>Your role</th><th>ID</th></tr>
            </thead>
            <tbody>
              {projects.map((p) => (
                <tr key={p.id} className="clickable">
                  <td><Link to={`/projects/${p.id}`}>{p.name}</Link></td>
                  <td className="muted tiny">{roleLabel(p.role)}</td>
                  <td><code className="muted">{p.id.slice(0, 8)}</code></td>
                </tr>
              ))}
            </tbody>
          </table>
        )}
      </div>
    </div>
    </>
  )
}
