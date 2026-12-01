import { useEffect, useState } from 'react'
import { Link } from 'react-router-dom'
import { api, ApiError } from '../api/client'
import type { Project } from '../api/types'
import { useAuth } from '../auth'
import { Breadcrumb } from '../components/Breadcrumb'

export function ProjectsPage() {
  const { onUnauthorized } = useAuth()
  const [projects, setProjects] = useState<Project[] | null>(null)
  const [error, setError] = useState<string | null>(null)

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
      <div className="card" style={{ padding: 0 }}>
        {projects === null ? (
          <div className="center-note">Loading…</div>
        ) : projects.length === 0 ? (
          <div className="center-note">No projects yet.</div>
        ) : (
          <table className="table">
            <thead>
              <tr><th>Name</th><th>ID</th></tr>
            </thead>
            <tbody>
              {projects.map((p) => (
                <tr key={p.id} className="clickable">
                  <td><Link to={`/projects/${p.id}`}>{p.name}</Link></td>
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
