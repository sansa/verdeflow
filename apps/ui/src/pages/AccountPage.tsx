import { useCallback, useEffect, useState, type FormEvent } from 'react'
import { api } from '../api/client'
import type { AccountSession, PersonalToken, Project, TokenScope } from '../api/types'
import { useAuth } from '../auth'
import { Breadcrumb } from '../components/Breadcrumb'
import { membershipError } from '../roles'
import { Select } from '../components/Select'
import { useConfirm } from '../components/confirm'

const MIN_PASSWORD = 12
const SCOPES: { scope: TokenScope; label: string }[] = [
  { scope: 'experiments:read', label: 'Read experiments' },
  { scope: 'experiments:write', label: 'Write experiments' },
  { scope: 'artifacts:read', label: 'Read evidence' },
]
const EXPIRY_DAYS = [7, 30, 90]

const infoBanner = { borderColor: 'var(--border-info)', background: 'var(--bg-info)', color: 'var(--text-info)' }

function PasswordCard() {
  const [current, setCurrent] = useState('')
  const [password, setPassword] = useState('')
  const [confirmation, setConfirmation] = useState('')
  const [message, setMessage] = useState<{ ok: boolean; text: string } | null>(null)
  const [busy, setBusy] = useState(false)
  const valid = current.length > 0 && password.length >= MIN_PASSWORD && password === confirmation

  async function submit(e: FormEvent) {
    e.preventDefault()
    if (!valid) return
    setBusy(true); setMessage(null)
    try {
      await api.changePassword(current, password, confirmation)
      setCurrent(''); setPassword(''); setConfirmation('')
      setMessage({ ok: true, text: 'Password changed. Your other sessions were signed out.' })
    } catch (err) { setMessage({ ok: false, text: membershipError(err, 'Could not change the password.') }) }
    finally { setBusy(false) }
  }

  return (
    <div className="card">
      <div className="section-title">Password</div>
      {message && <div className="banner" style={message.ok ? infoBanner : undefined}>{message.text}</div>}
      <form className="stack" onSubmit={submit} style={{ maxWidth: 360 }}>
        <div className="field" style={{ margin: 0 }}>
          <label htmlFor="acct-current">Current password</label>
          <input id="acct-current" className="input" type="password" autoComplete="current-password" value={current} onChange={(e) => setCurrent(e.target.value)} />
        </div>
        <div className="field" style={{ margin: 0 }}>
          <label htmlFor="acct-new">New password</label>
          <input id="acct-new" className="input" type="password" autoComplete="new-password" value={password} onChange={(e) => setPassword(e.target.value)} />
          {password.length > 0 && password.length < MIN_PASSWORD && <p className="muted tiny">At least {MIN_PASSWORD} characters.</p>}
        </div>
        <div className="field" style={{ margin: 0 }}>
          <label htmlFor="acct-confirm">Confirm new password</label>
          <input id="acct-confirm" className="input" type="password" autoComplete="new-password" value={confirmation} onChange={(e) => setConfirmation(e.target.value)} />
          {confirmation.length > 0 && confirmation !== password && <p className="muted tiny">Passwords do not match.</p>}
        </div>
        <button className="btn primary" type="submit" disabled={busy || !valid}>Change password</button>
      </form>
    </div>
  )
}

function SessionsCard() {
  const confirm = useConfirm()
  const { onUnauthorized } = useAuth()
  const [sessions, setSessions] = useState<AccountSession[] | null>(null)
  const [error, setError] = useState<string | null>(null)

  const load = useCallback(async () => {
    try { setSessions((await api.accountSessions()).sessions) } catch { setError('Could not load sessions.') }
  }, [])
  useEffect(() => { load() }, [load])

  async function end(session: AccountSession) {
    if (session.current && !(await confirm({ title: 'End this session?', message: 'You will be signed out of this browser.', confirmLabel: 'End session', tone: 'danger' }))) return
    try {
      await api.endSession(session.id)
      if (session.current) onUnauthorized()
      else await load()
    } catch (err) { setError(membershipError(err, 'Could not end the session.')) }
  }

  return (
    <div className="card">
      <div className="section-title">Signed-in sessions</div>
      {error && <div className="banner">{error}</div>}
      {sessions === null ? <p className="muted tiny">Loading…</p> : (
        <table className="table">
          <thead><tr><th>Signed in</th><th>Browser</th><th>IP address</th><th></th></tr></thead>
          <tbody>
            {sessions.map((s) => (
              <tr key={s.id}>
                <td>{new Date(s.created_at).toLocaleString()} {s.current && <span className="muted tiny">· this browser</span>}</td>
                <td className="muted tiny" style={{ maxWidth: 320, overflow: 'hidden', textOverflow: 'ellipsis', whiteSpace: 'nowrap' }}>{s.user_agent ?? '—'}</td>
                <td className="muted tiny">{s.ip_address ?? '—'}</td>
                <td style={{ textAlign: 'right' }}><button className="btn sm" onClick={() => end(s)}>{s.current ? 'Sign out' : 'End'}</button></td>
              </tr>
            ))}
          </tbody>
        </table>
      )}
    </div>
  )
}

function TokensCard() {
  const confirm = useConfirm()
  const [projects, setProjects] = useState<Project[]>([])
  const [projectId, setProjectId] = useState('')
  const [tokens, setTokens] = useState<PersonalToken[]>([])
  const [name, setName] = useState('')
  const [scopes, setScopes] = useState<TokenScope[]>(['experiments:read'])
  const [days, setDays] = useState(30)
  const [issued, setIssued] = useState<{ name: string; secret: string } | null>(null)
  const [error, setError] = useState<string | null>(null)
  const [busy, setBusy] = useState(false)

  useEffect(() => {
    api.projects().then((r) => {
      setProjects(r.projects)
      if (r.projects.length > 0) setProjectId(r.projects[0].id)
    }).catch(() => setError('Could not load projects.'))
  }, [])

  const load = useCallback(async () => {
    if (!projectId) return
    try { setTokens((await api.tokens(projectId)).tokens) } catch { setError('Could not load tokens.') }
  }, [projectId])
  useEffect(() => { load() }, [load])

  function toggle(scope: TokenScope) {
    setScopes((current) => current.includes(scope) ? current.filter((s) => s !== scope) : [...current, scope])
  }

  async function create(e: FormEvent) {
    e.preventDefault()
    if (!name.trim() || scopes.length === 0) return
    setBusy(true); setError(null); setIssued(null)
    try {
      const expires = new Date(Date.now() + days * 86_400_000).toISOString()
      const r = await api.createToken(projectId, name.trim(), scopes, expires)
      setIssued({ name: r.token.name, secret: r.secret })
      setName('')
      await load()
    } catch (err) { setError(membershipError(err, 'Could not create the token.')) }
    finally { setBusy(false) }
  }

  async function revoke(token: PersonalToken) {
    if (!(await confirm({ title: `Revoke "${token.name}"?`, message: 'Anything using this token stops working immediately.', confirmLabel: 'Revoke token', tone: 'danger' }))) return
    try { await api.revokeToken(projectId, token.id); await load() }
    catch (err) { setError(membershipError(err, 'Could not revoke the token.')) }
  }

  return (
    <div className="card">
      <div className="section-title">Personal access tokens</div>
      <p className="muted tiny">For the CLI and scripts. Each token works for one project, with the scopes you pick (never more than your role allows), and expires within 90 days.</p>
      {error && <div className="banner">{error}</div>}
      {projects.length === 0 ? <p className="muted tiny">You are not a member of any project yet.</p> : (
        <>
          <div className="field" style={{ maxWidth: 320 }}>
            <label htmlFor="tok-project">Project</label>
            <Select id="tok-project" value={projectId} onChange={(v) => { setProjectId(v); setIssued(null) }}
              options={projects.map((p) => ({ value: p.id, label: p.name }))} style={{ width: '100%' }} />
          </div>
          <form className="row" onSubmit={create} style={{ flexWrap: 'wrap', gap: 12, alignItems: 'flex-end' }}>
            <div className="field" style={{ margin: 0 }}>
              <label htmlFor="tok-name">Name</label>
              <input id="tok-name" className="input" placeholder="e.g. Lab laptop CLI" value={name} onChange={(e) => setName(e.target.value)} />
            </div>
            <div className="row" style={{ gap: 10 }}>
              {SCOPES.map(({ scope, label }) => (
                <label key={scope} className="tiny"><input type="checkbox" checked={scopes.includes(scope)} onChange={() => toggle(scope)} /> {label}</label>
              ))}
            </div>
            <div className="field" style={{ margin: 0 }}>
              <label htmlFor="tok-days">Expires in</label>
              <Select id="tok-days" value={String(days)} onChange={(v) => setDays(Number(v))}
                options={EXPIRY_DAYS.map((d) => ({ value: String(d), label: `${d} days` }))} style={{ width: '100%' }} />
            </div>
            <button className="btn primary" type="submit" disabled={busy || !name.trim() || scopes.length === 0}>Create token</button>
          </form>
          {issued && (
            <div style={{ marginTop: 12 }}>
              <div className="banner" style={infoBanner}>Copy the token for “{issued.name}” now. It is shown only once.</div>
              <div className="row" style={{ gap: 8 }}>
                <input className="input" readOnly value={issued.secret} onFocus={(e) => e.currentTarget.select()} aria-label="New token" />
                <button className="btn sm" type="button" onClick={() => navigator.clipboard?.writeText(issued.secret)}>Copy</button>
              </div>
            </div>
          )}
          {tokens.length > 0 && (
            <table className="table" style={{ marginTop: 12 }}>
              <thead><tr><th>Name</th><th>Scopes</th><th>Expires</th><th>Last used</th><th></th></tr></thead>
              <tbody>
                {tokens.map((t) => (
                  <tr key={t.id}>
                    <td>{t.name}</td>
                    <td className="muted tiny">{t.scopes.join(', ')}</td>
                    <td className="muted tiny">{new Date(t.expires_at).toLocaleDateString()}</td>
                    <td className="muted tiny">{t.last_used_at ? new Date(t.last_used_at).toLocaleString() : 'never'}</td>
                    <td style={{ textAlign: 'right' }}>
                      {t.revoked_at ? <span className="muted tiny">revoked</span> : <button className="btn sm" onClick={() => revoke(t)}>Revoke</button>}
                    </td>
                  </tr>
                ))}
              </tbody>
            </table>
          )}
        </>
      )}
    </div>
  )
}

export function AccountPage() {
  return (
    <>
    <Breadcrumb trail={[{ label: 'Account' }]} />
    <div className="page narrow">
      <h1 className="page-title">Account</h1>
      <p className="page-sub">Your password, where you're signed in, and tokens for the CLI.</p>
      <PasswordCard />
      <SessionsCard />
      <TokensCard />
    </div>
    </>
  )
}
