import { useCallback, useEffect, useState, type FormEvent } from 'react'
import { useParams } from 'react-router-dom'
import { api, ApiError } from '../api/client'
import type { Invitation, InvitationEmail, Membership, ProjectRole } from '../api/types'
import { Breadcrumb } from '../components/Breadcrumb'
import { INVITABLE_ROLES, membershipError, ROLE_INFO, roleLabel } from '../roles'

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
  const [invitations, setInvitations] = useState<Invitation[]>([])
  // An email with no account yet, offered as an invitation after Add.
  const [candidate, setCandidate] = useState<{ email: string; role: ProjectRole } | null>(null)
  // The just-created invite link: shown once, never retrievable again.
  const [issued, setIssued] = useState<{ email: string; url: string; status: InvitationEmail } | null>(null)
  const [copied, setCopied] = useState(false)

  const load = useCallback(async () => {
    try {
      const [r, inv] = await Promise.all([api.memberships(projectId), api.invitations(projectId)])
      setMembers(r.memberships)
      setInvitations(inv.invitations)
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
    setBusy(true); setError(null); setNotice(null); setCandidate(null); setIssued(null)
    try {
      await api.addMember(projectId, address, role)
      await load()
      setNotice(`Added ${address} as ${roleLabel(role)}.`)
      setEmail('')
    } catch (err) {
      const code = (err instanceof ApiError ? (err.body as { error?: string } | null)?.error : undefined)
      if (code === 'user_not_found') setCandidate({ email: address, role })
      else setError(membershipError(err, 'Could not add member.'))
    } finally { setBusy(false) }
  }

  async function sendInvitation() {
    if (!candidate) return
    setBusy(true); setError(null); setNotice(null); setCopied(false)
    try {
      const r = await api.invite(projectId, candidate.email, candidate.role)
      setIssued({ email: candidate.email, url: r.invite_url, status: r.email })
      setCandidate(null)
      setEmail('')
      await load()
    } catch (err) { setError(membershipError(err, 'Could not create the invitation.')) }
    finally { setBusy(false) }
  }

  async function copyLink() {
    if (!issued) return
    try { await navigator.clipboard.writeText(issued.url); setCopied(true) } catch { setCopied(false) }
  }

  function revoke(invitation: Invitation) {
    if (!window.confirm(`Revoke the invitation for ${invitation.email_address}? The link will stop working.`)) return
    act(() => api.revokeInvitation(projectId, invitation.id), 'Could not revoke the invitation.',
      `Revoked the invitation for ${invitation.email_address}.`)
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
            An existing account is added right away; for anyone else you can send an invitation.
          </p>

          {candidate && (
            <div className="banner" style={{ marginTop: 12, marginBottom: 0, borderColor: 'var(--border-info)', background: 'var(--bg-info)', color: 'var(--text-info)' }}>
              No account for <strong>{candidate.email}</strong> yet.{' '}
              {INVITABLE_ROLES.includes(candidate.role) ? (
                <>
                  <button className="btn sm primary" disabled={busy} onClick={sendInvitation} style={{ marginLeft: 8 }}>
                    Invite as {roleLabel(candidate.role)}
                  </button>
                  <button className="btn sm" disabled={busy} onClick={() => setCandidate(null)} style={{ marginLeft: 6 }}>Cancel</button>
                </>
              ) : (
                <> Lab operator can't be granted by invitation: invite them with another role; an administrator approves lab operators.</>
              )}
            </div>
          )}

          {issued && (
            <div style={{ marginTop: 12 }}>
              <div className="section-title">Invitation link for {issued.email}</div>
              <div className="row" style={{ gap: 8 }}>
                <input className="input" readOnly value={issued.url} onFocus={(e) => e.currentTarget.select()} aria-label="Invitation link" />
                <button className="btn sm" type="button" onClick={copyLink}>{copied ? 'Copied' : 'Copy'}</button>
              </div>
              <p className="muted tiny" style={{ marginBottom: 0 }}>
                {issued.status === 'sent'
                  ? 'Also emailed to them. '
                  : issued.status === 'failed'
                    ? 'The email could not be sent; share this link with them yourself. '
                    : 'Email delivery is not confirmed on this server; share this link with them yourself. '}
                It is shown only now, works once, and expires in 7 days.
              </p>
            </div>
          )}
        </div>

        {invitations.length > 0 && (
          <div className="card">
            <div className="section-title">Pending invitations</div>
            <table className="table">
              <thead><tr><th>Email</th><th>Role</th><th>Invited by</th><th>Expires</th><th></th></tr></thead>
              <tbody>
                {invitations.map((inv) => (
                  <tr key={inv.id}>
                    <td>{inv.email_address}</td>
                    <td>{roleLabel(inv.role)}</td>
                    <td className="muted tiny">{inv.invited_by}</td>
                    <td className="muted tiny">
                      {inv.state === 'expired' ? <span className="pill warning">Expired</span> : new Date(inv.expires_at).toLocaleDateString()}
                    </td>
                    <td style={{ textAlign: 'right' }}>
                      <button className="btn sm" disabled={busy} onClick={() => revoke(inv)}>Revoke</button>
                    </td>
                  </tr>
                ))}
              </tbody>
            </table>
          </div>
        )}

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
