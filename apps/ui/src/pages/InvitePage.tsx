import { useEffect, useState, type FormEvent } from 'react'
import { useNavigate } from 'react-router-dom'
import { api } from '../api/client'
import type { InvitationPreview } from '../api/types'
import { useAuth } from '../auth'
import { membershipError, roleLabel } from '../roles'

const MIN_PASSWORD = 12

// The invitation secret is in the URL fragment (/invite#vfinv_...), which the
// browser never sends to the server; it is posted in a request body instead.
function tokenFromLocation(): string {
  return decodeURIComponent(window.location.hash.replace(/^#/, ''))
}

export function InvitePage() {
  const navigate = useNavigate()
  const { refresh } = useAuth()
  const [token] = useState(tokenFromLocation)
  const [invitation, setInvitation] = useState<InvitationPreview | null>(null)
  const [error, setError] = useState<string | null>(token ? null : 'This invitation link is incomplete. Open the full link you were sent.')
  const [password, setPassword] = useState('')
  const [confirmation, setConfirmation] = useState('')
  const [busy, setBusy] = useState(false)

  useEffect(() => {
    if (!token) return
    api.lookupInvitation(token)
      .then((r) => setInvitation(r.invitation))
      .catch((e) => setError(membershipError(e, 'Could not open this invitation.')))
  }, [token])

  const tooShort = password.length > 0 && password.length < MIN_PASSWORD
  const mismatch = confirmation.length > 0 && confirmation !== password

  async function accept(e: FormEvent) {
    e.preventDefault()
    if (password.length < MIN_PASSWORD || password !== confirmation) return
    setBusy(true); setError(null)
    try {
      const r = await api.acceptInvitation(token, password, confirmation)
      window.history.replaceState(null, '', window.location.pathname) // drop the secret from the address bar
      await refresh()
      navigate(`/projects/${r.project.id}`, { replace: true })
    } catch (err) {
      setError(membershipError(err, 'Could not create your account.'))
    } finally { setBusy(false) }
  }

  return (
    <div className="login-wrap">
      <form className="card login-card" onSubmit={accept}>
        <img src="/logo-login.png" alt="VerdeFlow" className="login-logo" />
        {error && <div className="banner">{error}</div>}
        {invitation ? (
          <>
            <p className="page-sub">
              <strong>{invitation.invited_by}</strong> invited you to join <strong>{invitation.project_name}</strong> as{' '}
              {roleLabel(invitation.role).toLowerCase()}.
            </p>
            <div className="field">
              <label htmlFor="invite-email">Email</label>
              <input id="invite-email" className="input" value={invitation.email_address} readOnly />
            </div>
            <div className="field">
              <label htmlFor="invite-password">Choose a password</label>
              <input id="invite-password" className="input" type="password" autoComplete="new-password"
                value={password} onChange={(e) => setPassword(e.target.value)} required />
              {tooShort && <p className="muted tiny">At least {MIN_PASSWORD} characters.</p>}
            </div>
            <div className="field">
              <label htmlFor="invite-confirm">Confirm password</label>
              <input id="invite-confirm" className="input" type="password" autoComplete="new-password"
                value={confirmation} onChange={(e) => setConfirmation(e.target.value)} required />
              {mismatch && <p className="muted tiny">Passwords do not match.</p>}
            </div>
            <button className="btn primary" type="submit"
              disabled={busy || password.length < MIN_PASSWORD || password !== confirmation}>
              {busy ? 'Creating account…' : 'Create account and join'}
            </button>
            <p className="muted tiny" style={{ marginBottom: 0 }}>
              Expires {new Date(invitation.expires_at).toLocaleString()}.
            </p>
          </>
        ) : !error && <p className="muted">Checking your invitation…</p>}
      </form>
    </div>
  )
}
