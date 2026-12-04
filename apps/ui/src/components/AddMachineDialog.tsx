import { useState, type FormEvent } from 'react'
import { Link } from 'react-router-dom'
import { api, ApiError } from '../api/client'
import { MachineSetup } from './MachineSetup'
import { Modal } from './Modal'
import { Select } from './Select'

const ROLES = [
  { value: 'target', label: 'Target', hint: 'runs the service under test (and can measure itself)' },
  { value: 'collector', label: 'Collector', hint: 'measures with its instruments' },
  { value: 'load_generator', label: 'Load generator', hint: 'sends the load' },
  { value: 'other', label: 'Other' },
]
const SLUG = /^[A-Za-z0-9_-]+$/

/**
 * Adds a machine and issues its device-agent token in one step; the token is
 * shown once, with the install steps.
 */
export function AddMachineDialog({ onClose, onAdded }: { onClose: () => void; onAdded: () => void }) {
  const [slug, setSlug] = useState('')
  const [role, setRole] = useState('target')
  const [busy, setBusy] = useState(false)
  const [error, setError] = useState<string | null>(null)
  const [added, setAdded] = useState<{ slug: string; secret: string } | null>(null)
  const slugError = slug && !SLUG.test(slug) ? 'Letters, digits, - and _ only.' : null

  async function submit(e: FormEvent) {
    e.preventDefault()
    if (!slug.trim() || slugError) return
    setBusy(true); setError(null)
    try {
      const r = await api.createHost(slug.trim(), role, true)
      setAdded({ slug: r.host.slug ?? slug.trim(), secret: r.secret ?? '' })
      onAdded()
    } catch (err) {
      setError(err instanceof ApiError ? `Could not add the machine (${err.message}).` : 'Could not add the machine.')
    } finally {
      setBusy(false)
    }
  }

  return (
    <Modal title={added ? `Machine ${added.slug} added` : 'Add a machine'} onClose={onClose} wide>
      {added ? (
        <>
          <MachineSetup secret={added.secret} />
          <div className="modal-actions">
            <Link className="btn" to={`/devices/${added.slug}`} onClick={onClose}>Open machine</Link>
            <button type="button" className="btn primary" onClick={onClose}>Done</button>
          </div>
        </>
      ) : (
        <form onSubmit={submit}>
          {error && <div className="banner">{error}</div>}
          <div className="field">
            <label htmlFor="machine-slug">Name</label>
            <input id="machine-slug" className="input" placeholder="pi-01" value={slug} onChange={(e) => setSlug(e.target.value)}
              aria-invalid={!!slugError} autoComplete="off" />
            <div className="muted tiny">{slugError ?? <>Its registry id becomes <code>reg:host/{slug || 'name'}</code>; manifests refer to it by that.</>}</div>
          </div>
          <div className="field">
            <label>Role</label>
            <Select ariaLabel="Role" value={role} onChange={setRole} options={ROLES} style={{ width: '100%' }} />
          </div>
          <div className="modal-actions">
            <button type="button" className="btn" onClick={onClose}>Cancel</button>
            <button type="submit" className="btn primary" disabled={busy || !slug.trim() || !!slugError}>
              {busy ? 'Adding…' : 'Add and create token'}
            </button>
          </div>
        </form>
      )}
    </Modal>
  )
}
