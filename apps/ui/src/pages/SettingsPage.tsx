import { useCallback, useEffect, useState, type FormEvent } from 'react'
import { api, ApiError } from '../api/client'
import type { MailSettingsState } from '../api/types'
import { Breadcrumb } from '../components/Breadcrumb'
import { membershipError } from '../roles'
import { Select } from '../components/Select'
import { useConfirm } from '../components/confirm'

const infoBanner = { borderColor: 'var(--border-info)', background: 'var(--bg-info)', color: 'var(--text-info)' }

const SOURCE_TEXT: Record<string, string> = {
  database: 'Using the settings saved here.',
  credentials: "Using the server's Rails credentials (nothing saved here).",
  none: 'Not configured: no email is sent. Invitation links must be shared by hand, and password resets cannot be delivered.',
}

interface Form {
  smtp_address: string
  smtp_port: string
  enable_starttls: boolean
  smtp_username: string
  smtp_password: string
  smtp_authentication: string
  smtp_domain: string
  from_address: string
}

const EMPTY: Form = {
  smtp_address: '', smtp_port: '587', enable_starttls: true, smtp_username: '', smtp_password: '',
  smtp_authentication: 'plain', smtp_domain: '', from_address: '',
}

function EmailSettingsCard() {
  const confirm = useConfirm()
  const [state, setState] = useState<MailSettingsState | null>(null)
  const [form, setForm] = useState<Form>(EMPTY)
  const [clearPassword, setClearPassword] = useState(false)
  const [message, setMessage] = useState<{ ok: boolean; text: string } | null>(null)
  const [busy, setBusy] = useState(false)
  const [testTo, setTestTo] = useState('')
  const [testResult, setTestResult] = useState<{ ok: boolean; text: string } | null>(null)

  const apply = useCallback((next: MailSettingsState) => {
    setState(next)
    const s = next.settings
    setForm(s ? {
      smtp_address: s.smtp_address, smtp_port: String(s.smtp_port), enable_starttls: s.enable_starttls,
      smtp_username: s.smtp_username ?? '', smtp_password: '', smtp_authentication: s.smtp_authentication ?? 'plain',
      smtp_domain: s.smtp_domain ?? '', from_address: s.from_address,
    } : { ...EMPTY, from_address: next.credentials.from_address })
    setClearPassword(false)
  }, [])

  useEffect(() => {
    api.mailSettings().then(apply).catch(() => setMessage({ ok: false, text: 'Could not load email settings.' }))
  }, [apply])

  const set = (key: keyof Form) => (value: string | boolean) => setForm((f) => ({ ...f, [key]: value }))

  async function save(e: FormEvent) {
    e.preventDefault()
    setBusy(true); setMessage(null)
    const withUser = form.smtp_username.trim() !== ''
    try {
      const next = await api.saveMailSettings({
        smtp_address: form.smtp_address, smtp_port: Number(form.smtp_port), enable_starttls: form.enable_starttls,
        smtp_username: form.smtp_username, smtp_authentication: withUser ? form.smtp_authentication : '',
        smtp_domain: form.smtp_domain, from_address: form.from_address,
        ...(form.smtp_password ? { smtp_password: form.smtp_password } : {}),
        ...(clearPassword || !withUser ? { clear_password: true } : {}),
      })
      apply(next)
      setMessage({ ok: true, text: 'Saved. New emails use these settings immediately. Send a test email to check them.' })
    } catch (err) {
      setMessage({ ok: false, text: membershipError(err, 'Could not save the settings.') })
    } finally { setBusy(false) }
  }

  async function remove() {
    if (!(await confirm({ title: 'Remove the saved email settings?', message: 'Email falls back to the server credentials, or stops if none are configured.', confirmLabel: 'Remove settings', tone: 'danger' }))) return
    setBusy(true); setMessage(null)
    try { apply(await api.removeMailSettings()); setMessage({ ok: true, text: 'Saved settings removed.' }) }
    catch (err) { setMessage({ ok: false, text: membershipError(err, 'Could not remove the settings.') }) }
    finally { setBusy(false) }
  }

  async function sendTest(e: FormEvent) {
    e.preventDefault()
    setBusy(true); setTestResult(null)
    try {
      const r = await api.sendTestEmail(testTo.trim())
      setTestResult(
        r.status === 'sent' ? { ok: true, text: `Sent to ${testTo.trim()}. Check the inbox (and spam folder).` }
        : r.status === 'unconfirmed' ? { ok: true, text: 'Handed off, but this server does not report delivery errors, so success is not confirmed.' }
        : r.status === 'not_configured' ? { ok: false, text: 'No email is configured, so nothing was sent.' }
        : { ok: false, text: `Sending failed: ${r.error ?? 'unknown error'}` })
    } catch (err) {
      setTestResult({ ok: false, text: err instanceof ApiError ? membershipError(err, 'Could not send the test email.') : 'Could not send the test email.' })
    } finally { setBusy(false) }
  }

  const saved = state?.settings
  const withUser = form.smtp_username.trim() !== ''

  return (
    <div className="card">
      <div className="section-title">Email</div>
      <p className="muted tiny">Outgoing mail for invitations and password resets. Settings saved here take effect immediately and override the server's credentials.</p>
      {state && (
        <div className="banner" style={state.source === 'none' ? undefined : infoBanner}>
          {SOURCE_TEXT[state.source]}
          {state.source === 'credentials' && state.credentials.smtp_address && <> SMTP host <code>{state.credentials.smtp_address}</code>.</>}
          {saved?.updated_by && <> Last changed by {saved.updated_by} on {new Date(saved.updated_at).toLocaleString()}.</>}
        </div>
      )}
      {saved && !saved.password_readable && (
        <div className="banner">The stored SMTP password can no longer be decrypted (the server's encryption keys changed). Enter it again.</div>
      )}
      {message && <div className="banner" style={message.ok ? infoBanner : undefined}>{message.text}</div>}

      <form className="stack" onSubmit={save} style={{ maxWidth: 520 }}>
        <div className="row" style={{ gap: 12 }}>
          <div className="field" style={{ margin: 0, flex: 3 }}>
            <label htmlFor="smtp-address">SMTP server</label>
            <input id="smtp-address" className="input" placeholder="smtp.example.org" value={form.smtp_address}
              onChange={(e) => set('smtp_address')(e.target.value)} required />
          </div>
          <div className="field" style={{ margin: 0, flex: 1 }}>
            <label htmlFor="smtp-port">Port</label>
            <input id="smtp-port" className="input" type="number" min={1} max={65535} value={form.smtp_port}
              onChange={(e) => set('smtp_port')(e.target.value)} required />
          </div>
        </div>
        <label className="tiny"><input type="checkbox" checked={form.enable_starttls} onChange={(e) => set('enable_starttls')(e.target.checked)} /> Use STARTTLS when the server offers it</label>
        <div className="row" style={{ gap: 12 }}>
          <div className="field" style={{ margin: 0, flex: 1 }}>
            <label htmlFor="smtp-user">Username (optional)</label>
            <input id="smtp-user" className="input" autoComplete="off" value={form.smtp_username}
              onChange={(e) => set('smtp_username')(e.target.value)} />
          </div>
          <div className="field" style={{ margin: 0, flex: 1 }}>
            <label htmlFor="smtp-password">Password</label>
            <input id="smtp-password" className="input" type="password" autoComplete="new-password" disabled={!withUser || clearPassword}
              placeholder={saved?.password_set ? 'Stored; leave blank to keep' : ''} value={form.smtp_password}
              onChange={(e) => set('smtp_password')(e.target.value)} />
          </div>
        </div>
        {withUser && (
          <div className="row" style={{ gap: 12, alignItems: 'center' }}>
            <div className="field" style={{ margin: 0 }}>
              <label htmlFor="smtp-auth">Authentication</label>
              <Select id="smtp-auth" value={form.smtp_authentication} onChange={(v) => set('smtp_authentication')(v)} style={{ width: '100%' }}
                options={[
                  { value: 'plain', label: 'plain', hint: 'Most providers' },
                  { value: 'login', label: 'login' },
                  { value: 'cram_md5', label: 'cram_md5' },
                ]} />
            </div>
            {saved?.password_set && (
              <label className="tiny"><input type="checkbox" checked={clearPassword} onChange={(e) => setClearPassword(e.target.checked)} /> Remove the stored password</label>
            )}
          </div>
        )}
        <div className="field" style={{ margin: 0 }}>
          <label htmlFor="smtp-domain">HELO domain (optional)</label>
          <input id="smtp-domain" className="input" placeholder="example.org" value={form.smtp_domain} onChange={(e) => set('smtp_domain')(e.target.value)} />
        </div>
        <div className="field" style={{ margin: 0 }}>
          <label htmlFor="mail-from">Send from</label>
          <input id="mail-from" className="input" placeholder="VerdeFlow <no-reply@example.org>" value={form.from_address}
            onChange={(e) => set('from_address')(e.target.value)} required />
        </div>
        <div className="row" style={{ gap: 8 }}>
          <button className="btn primary" type="submit" disabled={busy}>Save</button>
          {saved && <button className="btn" type="button" disabled={busy} onClick={remove}>Remove saved settings</button>}
        </div>
        <p className="muted tiny" style={{ margin: 0 }}>The password is stored encrypted and is never shown again.</p>
      </form>

      <form className="row" onSubmit={sendTest} style={{ gap: 8, marginTop: 16 }}>
        <input className="input" type="email" placeholder="Send a test email to…" value={testTo} onChange={(e) => setTestTo(e.target.value)}
          style={{ maxWidth: 300 }} required />
        <button className="btn" type="submit" disabled={busy || !testTo.trim()}>Send test email</button>
      </form>
      {testResult && <div className="banner" style={{ marginTop: 8, ...(testResult.ok ? infoBanner : {}) }}>{testResult.text}</div>}
    </div>
  )
}

export function SettingsPage() {
  return (
    <>
    <Breadcrumb trail={[{ label: 'Settings' }]} />
    <div className="page narrow">
      <h1 className="page-title">Settings</h1>
      <p className="page-sub">Installation settings for system administrators. Changes are audited.</p>
      <EmailSettingsCard />
    </div>
    </>
  )
}
