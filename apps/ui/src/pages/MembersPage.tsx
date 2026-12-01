import { useCallback, useEffect, useState, type FormEvent } from 'react'
import { useParams } from 'react-router-dom'
import { api, ApiError } from '../api/client'
import type { Membership, ProjectRole } from '../api/types'
import { Breadcrumb } from '../components/Breadcrumb'
import { membershipError, ROLE_INFO, roleLabel } from '../roles'

const ROLES = Object.keys(ROLE_INFO) as ProjectRole[]

export function MembersPage() {
  const { projectId = '' } = useParams()
  const [projectName, setProjectName] = useState<string | null>(null)
  const [members, setMembers] = useState<Membership[] | null>(null)
  const [denied, setDenied] = useState(false)
  const [error, setError] = useState<string | null>(null)
  const [notice, setNotice] = useState<string | null>(null)
  const [busy, setBusy] = useState(false)
  const [email, setEmail] = useState('')
  const [role, setRole] = useState<ProjectRole>('researcher')

  const load = useCallback(async () => {
    try {
      const r = await api.memberships(projectId)
      setMembers(r.memberships)
    } catch (e) {
      if (e instanceof ApiError && (e.status === 404 || e.status === 403)) setDenied(true)
      else setError('Could not load members.')
    }
  }, [projectId])

  useEffect(() => {
    api.project(projectId).then((r) => setProjectName(r.project.name)).catch(() => {})
    load()
  }, [projectId, load])

  const act = useCallback(async (fn: () => Promise<unknown>, fallback: string, done: string) => {
    setBusy(true); setError(null); setNotice(null)
    try { await fn(); await load(); setNotice(done); return true }
    catch (e) { setError(membershipError(e, fallback)); return false }
    finally { setBusy(false) }
  }, [load])

  async function add(e: FormEvent) {
    e.preventDefault()
    const address = email.trim()
    if (!address) return
    const ok = await act(() => api.addMember(projectId, address, role), 'Could not add member.',
      `Added ${address} as ${roleLabel(role)}.`)
    if (ok) setEmail('')
  }

  function changeRole(member: Membership, next: ProjectRole) {
    if (next === member.role) return
    act(() => api.updateMember(projectId, member.id, next), 'Could not change role.',
      `${member.email_address} is now ${roleLabel(next)}.`)
  }

  function remove(member: Membership) {
    const who = member.you ? 'yourself' : member.email_address
    if (!window.confirm(`Remove ${who} from ${projectName ?? 'this project'}?`)) return
    act(() => api.removeMember(projectId, member.id), 'Could not remove member.', `Removed ${member.email_address}.`)
  }

  return (
    <>
    <Breadcrumb trail={[
      { label: 'Projects', to: '/projects' },
      { label: projectName ?? 'Project', to: `/projects/${projectId}` },
      { label: 'Members' },
    ]} />
    <div className="page">
      <h1 className="page-title">Members · {projectName ?? 'Project'}</h1>
      <p className="page-sub">Who can see and run experiments in this project. Every change is audited.</p>
      {error && <div className="banner">{error}</div>}
      {notice && <div className="banner" style={{
        borderColor: 'var(--border-info)', background: 'var(--bg-info)', color: 'var(--text-info)',
      }}>{notice}</div>}

      {denied ? (
        <div className="card"><p className="muted">Only project maintainers and system administrators can manage members.</p></div>
      ) : (
        <>
        <div className="card">
          <div className="section-title">Add a member</div>
          <form className="row" onSubmit={add} style={{ flexWrap: 'wrap', gap: 8 }}>
            <input className="input" type="email" placeholder="Email of an existing account" value={email}
              onChange={(e) => setEmail(e.target.value)} style={{ maxWidth: 300 }} required />
            <select className="input" value={role} onChange={(e) => setRole(e.target.value as ProjectRole)} style={{ maxWidth: 180 }}>
              {ROLES.map((r) => <option key={r} value={r}>{ROLE_INFO[r].label}</option>)}
            </select>
            <button className="btn primary" type="submit" disabled={busy}>Add</button>
          </form>
          <p className="muted tiny" style={{ marginTop: 8, marginBottom: 0 }}>
            The person needs an account already; inviting new people is coming in a later change.
          </p>
        </div>

        <div className="card">
          <div className="section-title">Members</div>
          {members === null ? <p className="muted tiny">Loading…</p> : (
            <table className="table">
              <thead><tr><th>Email</th><th>Role</th><th>Since</th><th></th></tr></thead>
              <tbody>
                {members.map((m) => (
                  <tr key={m.id}>
                    <td>{m.email_address} {m.you && <span className="muted tiny">· you</span>}</td>
                    <td>
                      <select className="input" value={m.role} disabled={busy} aria-label={`Role for ${m.email_address}`}
                        onChange={(e) => changeRole(m, e.target.value as ProjectRole)} style={{ maxWidth: 180 }}>
                        {ROLES.map((r) => (
                          <option key={r} value={r} disabled={r === 'lab_operator' && !m.lab_operator_approved}>
                            {ROLE_INFO[r].label}
                          </option>
                        ))}
                      </select>
                    </td>
                    <td className="muted tiny">{new Date(m.created_at).toLocaleDateString()}</td>
                    <td style={{ textAlign: 'right' }}>
                      <button className="btn sm" disabled={busy} onClick={() => remove(m)}>Remove</button>
                    </td>
                  </tr>
                ))}
              </tbody>
            </table>
          )}
        </div>

        <div className="card">
          <div className="section-title">Roles</div>
          <table className="table">
            <tbody>
              {ROLES.map((r) => (
                <tr key={r}><td style={{ width: 140 }}>{ROLE_INFO[r].label}</td><td className="muted">{ROLE_INFO[r].description}</td></tr>
              ))}
            </tbody>
          </table>
        </div>
        </>
      )}
    </div>
    </>
  )
}
