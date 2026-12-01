import { useState, type FormEvent } from 'react'
import { Link } from 'react-router-dom'
import { api } from '../api/client'
import { membershipError } from '../roles'

// Always reports the same outcome, so it never reveals whether an email has an account.
export function ForgotPasswordPage() {
  const [email, setEmail] = useState('')
  const [sent, setSent] = useState(false)
  const [error, setError] = useState<string | null>(null)
  const [busy, setBusy] = useState(false)

  async function submit(e: FormEvent) {
    e.preventDefault()
    setBusy(true); setError(null)
    try { await api.requestPasswordReset(email.trim()); setSent(true) }
    catch (err) { setError(membershipError(err, 'Could not request a reset.')) }
    finally { setBusy(false) }
  }

  return (
    <div className="login-wrap">
      <form className="card login-card" onSubmit={submit}>
        <img src="/logo-login.png" alt="VerdeFlow" className="login-logo" />
        {error && <div className="banner">{error}</div>}
        {sent ? (
          <p className="page-sub">If an account exists for <strong>{email.trim()}</strong>, we've emailed a link to choose a new password. It expires soon and works once.</p>
        ) : (
          <>
            <p className="page-sub">Enter your account email and we'll send you a link to choose a new password.</p>
            <div className="field">
              <label htmlFor="forgot-email">Email</label>
              <input id="forgot-email" className="input" type="email" value={email} onChange={(e) => setEmail(e.target.value)} required />
            </div>
            <button className="btn primary" type="submit" disabled={busy || !email.trim()}>{busy ? 'Sending…' : 'Send reset link'}</button>
          </>
        )}
        <p className="muted tiny" style={{ marginBottom: 0 }}><Link to="/">Back to sign in</Link></p>
      </form>
    </div>
  )
}
