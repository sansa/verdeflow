import { useCallback, useEffect, useState } from 'react'
import { api, ApiError } from '../api/client'
import type { AdminUser } from '../api/types'
import { Breadcrumb } from '../components/Breadcrumb'
import { StatusPill } from '../components/StatusPill'
import { membershipError, roleLabel } from '../roles'
import { useConfirm, type ConfirmOptions } from '../components/confirm'

type Changes = Partial<{ lab_operator: boolean; system_admin: boolean; disabled: boolean }>

// Installation administration (system admins): approve lab operators, grant
// system admin, and disable or re-enable accounts. The server enforces the
// safeguards (no self-lockout, at least one active admin).
export function UsersPage() {
  const confirm = useConfirm()
  const [users, setUsers] = useState<AdminUser[] | null>(null)
  const [denied, setDenied] = useState(false)
  const [error, setError] = useState<string | null>(null)
  const [notice, setNotice] = useState<string | null>(null)
  const [busy, setBusy] = useState(false)
  const [filter, setFilter] = useState('')

  const load = useCallback(async () => {
    try { setUsers((await api.adminUsers()).users) }
    catch (e) {
      if (e instanceof ApiError && (e.status === 404 || e.status === 403)) setDenied(true)
      else setError('Could not load accounts.')
    }
  }, [])

  useEffect(() => { load() }, [load])

  // `ask` names a consequential change; the change waits for confirmation.
  async function change(user: AdminUser, changes: Changes, done: string, ask?: ConfirmOptions) {
    if (ask && !(await confirm(ask))) return
    setBusy(true); setError(null); setNotice(null)
    try { await api.updateAdminUser(user.id, changes); await load(); setNotice(done) }
    catch (e) { setError(membershipError(e, 'Could not update the account.')) }
    finally { setBusy(false) }
  }

  const shown = (users ?? []).filter((u) => u.email_address.includes(filter.trim().toLowerCase()))

  return (
    <>
    <Breadcrumb trail={[{ label: 'Users' }]} />
    <div className="page">
      <h1 className="page-title">Users</h1>
      <p className="page-sub">Every account on this installation. Changes are audited. Project roles are set on each project's Members page.</p>
      {error && <div className="banner">{error}</div>}
      {notice && <div className="banner" style={{ borderColor: 'var(--border-info)', background: 'var(--bg-info)', color: 'var(--text-info)' }}>{notice}</div>}
      {denied ? (
        <div className="card"><p className="muted">Only system administrators can manage accounts.</p></div>
      ) : (
        <div className="card">
          <input className="input" placeholder="Filter by email" value={filter} onChange={(e) => setFilter(e.target.value)}
            style={{ maxWidth: 300, marginBottom: 12 }} />
          {users === null ? <p className="muted tiny">Loading…</p> : (
            <table className="table">
              <thead><tr><th>Email</th><th>Status</th><th>Lab operator</th><th>System admin</th><th>Projects</th><th></th></tr></thead>
              <tbody>
                {shown.map((u) => (
                  <tr key={u.id}>
                    <td>{u.email_address} {u.you && <span className="muted tiny">· you</span>}</td>
                    <td><StatusPill state={u.disabled ? 'failed' : 'succeeded'} label={u.disabled ? 'Disabled' : 'Active'} /></td>
                    <td>
                      <input type="checkbox" checked={u.lab_operator} disabled={busy} aria-label={`Lab operator: ${u.email_address}`}
                        onChange={(e) => change(u, { lab_operator: e.target.checked },
                          `${u.email_address} is ${e.target.checked ? 'now' : 'no longer'} an approved lab operator.`)} />
                    </td>
                    <td>
                      <input type="checkbox" checked={u.system_admin} disabled={busy || u.you} aria-label={`System admin: ${u.email_address}`}
                        title={u.you ? "You can't remove your own administrator rights" : undefined}
                        onChange={(e) => change(u, { system_admin: e.target.checked },
                          `${u.email_address} is ${e.target.checked ? 'now' : 'no longer'} a system administrator.`,
                          e.target.checked ? {
                            title: `Make ${u.email_address} a system administrator?`,
                            message: 'They can manage every account and project.', confirmLabel: 'Make administrator',
                          } : undefined)} />
                    </td>
                    <td className="muted tiny">
                      {u.memberships.length === 0 ? '—' : u.memberships.map((m) => `${m.project_name} (${roleLabel(m.role)})`).join(', ')}
                    </td>
                    <td style={{ textAlign: 'right' }}>
                      {u.disabled
                        ? <button className="btn sm" disabled={busy} onClick={() => change(u, { disabled: false }, `Re-enabled ${u.email_address}.`)}>Enable</button>
                        : <button className="btn sm" disabled={busy || u.you} onClick={() => change(u, { disabled: true }, `Disabled ${u.email_address}.`,
                            {
                              title: `Disable ${u.email_address}?`,
                              message: 'They are signed out everywhere and their personal tokens are revoked.',
                              confirmLabel: 'Disable account', tone: 'danger',
                            })}>Disable</button>}
                    </td>
                  </tr>
                ))}
              </tbody>
            </table>
          )}
          <p className="muted tiny" style={{ marginBottom: 0 }}>
            New people join through a project invitation (Members page). Disabled accounts keep their audit history.
          </p>
        </div>
      )}
    </div>
    </>
  )
}
