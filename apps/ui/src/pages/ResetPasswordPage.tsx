import { useState, type FormEvent } from 'react'
import { Link } from 'react-router-dom'
import { api } from '../api/client'
import { membershipError } from '../roles'

const MIN_PASSWORD = 12

// The reset token is in the URL fragment (/reset-password#...), which the browser
// never sends to the server; it is posted in the request body instead.
export function ResetPasswordPage() {
  const [token] = useState(() => decodeURIComponent(window.location.hash.replace(/^#/, '')))
  const [password, setPassword] = useState('')
  const [confirmation, setConfirmation] = useState('')
  const [done, setDone] = useState(false)
  const [error, setError] = useState<string | null>(token ? null : 'This reset link is incomplete. Open the full link from the email.')
  const [busy, setBusy] = useState(false)

  async function submit(e: FormEvent) {
    e.preventDefault()
    if (password.length < MIN_PASSWORD || password !== confirmation) return
    setBusy(true); setError(null)
    try {
      await api.completePasswordReset(token, password, confirmation)
      window.history.replaceState(null, '', window.location.pathname) // drop the token from the address bar
      setDone(true)
    } catch (err) { setError(membershipError(err, 'Could not reset the password.')) }
    finally { setBusy(false) }
  }

  return (
    <div className="login-wrap">
      <form className="card login-card" onSubmit={submit}>
        <img src="/logo-login.png" alt="VerdeFlow" className="login-logo" />
        {error && <div className="banner">{error}</div>}
        {done ? (
          <p className="page-sub">Your password was changed and you were signed out everywhere. <Link to="/">Sign in</Link> with the new password.</p>
        ) : token && (
          <>
            <p className="page-sub">Choose a new password. This signs you out everywhere and revokes your personal tokens.</p>
            <div className="field">
              <label htmlFor="reset-password">New password</label>
              <input id="reset-password" className="input" type="password" autoComplete="new-password" value={password}
                onChange={(e) => setPassword(e.target.value)} required />
              {password.length > 0 && password.length < MIN_PASSWORD && <p className="muted tiny">At least {MIN_PASSWORD} characters.</p>}
            </div>
            <div className="field">
              <label htmlFor="reset-confirm">Confirm password</label>
              <input id="reset-confirm" className="input" type="password" autoComplete="new-password" value={confirmation}
                onChange={(e) => setConfirmation(e.target.value)} required />
              {confirmation.length > 0 && confirmation !== password && <p className="muted tiny">Passwords do not match.</p>}
            </div>
            <button className="btn primary" type="submit" disabled={busy || password.length < MIN_PASSWORD || password !== confirmation}>
              {busy ? 'Saving…' : 'Set new password'}
            </button>
          </>
        )}
        {!done && <p className="muted tiny" style={{ marginBottom: 0 }}><Link to="/forgot-password">Request a new link</Link></p>}
      </form>
    </div>
  )
}
