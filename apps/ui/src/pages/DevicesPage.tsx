import { useCallback, useEffect, useState, type FormEvent } from 'react'
import { api, ApiError } from '../api/client'
import type { DeviceChannel, DeviceHost } from '../api/types'
import { Breadcrumb } from '../components/Breadcrumb'
import { StatusPill } from '../components/StatusPill'

const HOST_ROLES = ['collector', 'target', 'load_generator', 'control', 'other']
const NEXT_STATES: Record<string, string[]> = {
  planned: ['commissioning', 'retired'],
  commissioning: ['available', 'quarantined', 'retired'],
  available: ['maintenance', 'quarantined', 'retired'],
  maintenance: ['available', 'quarantined', 'retired'],
  quarantined: ['maintenance', 'retired'],
  retired: [],
}
const DEFAULT_CAPABILITY = `{
  "measurement_class": "hardware_measured",
  "observable": "raw_current_voltage",
  "boundary": "dc_rail",
  "clock": { "source": "device_monotonic", "alignable": true },
  "channels": [
    { "id": "ch_i", "quantity": "current", "unit": "A" },
    { "id": "ch_v", "quantity": "voltage", "unit": "V" }
  ]
}`

function lastSeen(ch: DeviceChannel): string {
  if (!ch.last_seen_at) return 'never'
  const secs = Math.max(0, Math.round((Date.now() - new Date(ch.last_seen_at).getTime()) / 1000))
  const ago = secs < 60 ? `${secs}s ago` : secs < 3600 ? `${Math.round(secs / 60)}m ago` : `${Math.round(secs / 3600)}h ago`
  return `${ago}${ch.last_seen_by ? ` · ${ch.last_seen_by}` : ''}`
}

export function DevicesPage() {
  const [hosts, setHosts] = useState<DeviceHost[]>([])
  const [canManage, setCanManage] = useState(false)
  const [error, setError] = useState<string | null>(null)
  const [busy, setBusy] = useState(false)

  // Commission-form state.
  const [hostSlug, setHostSlug] = useState('')
  const [hostRole, setHostRole] = useState('collector')
  const [instHost, setInstHost] = useState('')
  const [instSlug, setInstSlug] = useState('')
  const [instModel, setInstModel] = useState('')
  const [instDriver, setInstDriver] = useState('')
  const [instBus, setInstBus] = useState('1')
  const [instAddress, setInstAddress] = useState('0x40')
  const [chanInst, setChanInst] = useState('')
  const [chanSlug, setChanSlug] = useState('')
  const [chanCap, setChanCap] = useState(DEFAULT_CAPABILITY)

  const reportError = useCallback((err: unknown, fallback: string) => {
    setError(err instanceof ApiError ? `${fallback} (${err.message})` : fallback)
  }, [])

  const refresh = useCallback(async () => {
    try {
      const r = await api.devices()
      setHosts(r.hosts)
      setCanManage(r.can_manage)
    } catch (e) {
      reportError(e, 'Could not load devices.')
    }
  }, [reportError])

  useEffect(() => { refresh() }, [refresh])

  const run = useCallback(async (fn: () => Promise<unknown>, fallback: string) => {
    setBusy(true); setError(null)
    try { await fn(); await refresh() } catch (e) { reportError(e, fallback) } finally { setBusy(false) }
  }, [refresh, reportError])

  async function addHost(e: FormEvent) {
    e.preventDefault()
    if (!hostSlug.trim()) return
    await run(() => api.createHost(hostSlug.trim(), hostRole), 'Could not commission host.')
    setHostSlug('')
  }
  async function addInstrument(e: FormEvent) {
    e.preventDefault()
    if (!instHost || !instSlug.trim() || !instModel.trim()) return
    const connection = instDriver === 'ina260'
      ? { i2c_bus: Number(instBus), address: Number.parseInt(instAddress, instAddress.trim().toLowerCase().startsWith('0x') ? 16 : 10) }
      : undefined
    await run(() => api.createInstrument(instHost, instSlug.trim(), instModel.trim(), undefined, instDriver || undefined, connection),
      'Could not commission instrument.')
    setInstSlug(''); setInstModel('')
  }
  async function addChannel(e: FormEvent) {
    e.preventDefault()
    if (!chanInst || !chanSlug.trim()) return
    let capability: unknown
    try { capability = JSON.parse(chanCap) } catch { setError('Capability is not valid JSON.'); return }
    await run(() => api.createChannel(chanInst, chanSlug.trim(), capability), 'Could not commission channel.')
    setChanSlug('')
  }

  const instrumentOptions = hosts.flatMap((h) => h.instruments.map((i) => i.resource_id))

  return (
    <>
    <Breadcrumb trail={[{ label: 'Devices' }]} />
    <div className="page">
      <h1 className="page-title">Devices</h1>
      <p className="page-sub">
        The lab instrument registry. A channel must reach <strong>available</strong> before a manifest can reference it.
        {!canManage && ' Commissioning is restricted to lab operators.'}
      </p>
      {error && <div className="banner">{error}</div>}

      {hosts.length === 0 ? (
        <div className="card"><p className="muted tiny" style={{ margin: 0 }}>No devices commissioned yet.</p></div>
      ) : hosts.map((host) => (
        <div className="card" key={host.resource_id}>
          <div className="spread" style={{ marginBottom: 8 }}>
            <div className="row">
              <strong>{host.resource_id}</strong>
              <span className="pill info">{host.role}</span>
            </div>
            <StatusPill state={host.state} />
          </div>
          {host.instruments.length === 0 ? <p className="muted tiny">No instruments.</p> : host.instruments.map((inst) => (
            <div key={inst.resource_id} style={{ borderTop: '1px solid var(--border)', paddingTop: 10, marginTop: 10 }}>
              <div className="row" style={{ marginBottom: 6 }}>
                <span className="muted">{inst.resource_id}</span>
                <span className="muted tiny">· {inst.model}{inst.serial ? ` (${inst.serial})` : ''}</span>
                {inst.connection?.address !== undefined && (
                  <span className="pill info">i2c-{inst.connection.i2c_bus} · 0x{inst.connection.address.toString(16).padStart(2, '0')}</span>
                )}
              </div>
              <table className="table">
                <thead><tr><th>Channel</th><th>Capability</th><th>State</th><th>Last agent contact</th>{canManage && <th></th>}</tr></thead>
                <tbody>
                  {inst.channels.map((ch) => (
                    <tr key={ch.resource_id}>
                      <td><code className="muted">{ch.resource_id}</code></td>
                      <td className="muted tiny">{[ch.measurement_class, ch.observable, ch.boundary].filter(Boolean).join(' · ') || '—'}</td>
                      <td><StatusPill state={ch.state} /></td>
                      <td className="muted tiny">{lastSeen(ch)}</td>
                      {canManage && (
                        <td style={{ textAlign: 'right' }}>
                          <div className="row" style={{ justifyContent: 'flex-end', gap: 6 }}>
                            {(NEXT_STATES[ch.state] ?? []).map((s) => (
                              <button key={s} className="btn sm" disabled={busy}
                                onClick={() => run(() => api.transitionChannel(ch.resource_id, s), `Could not move channel to ${s}.`)}>
                                {s === 'available' ? 'Commission' : s}
                              </button>
                            ))}
                          </div>
                        </td>
                      )}
                    </tr>
                  ))}
                  {inst.channels.length === 0 && <tr><td colSpan={canManage ? 5 : 4} className="muted tiny">No channels.</td></tr>}
                </tbody>
              </table>
            </div>
          ))}
        </div>
      ))}

      {canManage && (
        <div className="card" style={{ background: 'var(--bg-secondary)' }}>
          <div className="section-title">Commission a device</div>
          <form className="row" onSubmit={addHost} style={{ flexWrap: 'wrap', alignItems: 'flex-end', gap: 10, marginBottom: 12 }}>
            <div className="field" style={{ margin: 0 }}>
              <label>Host slug</label>
              <input className="input" placeholder="pi-01" value={hostSlug} onChange={(e) => setHostSlug(e.target.value)} style={{ maxWidth: 160 }} />
            </div>
            <div className="field" style={{ margin: 0 }}>
              <label>Role</label>
              <select className="input" value={hostRole} onChange={(e) => setHostRole(e.target.value)}>
                {HOST_ROLES.map((r) => <option key={r} value={r}>{r}</option>)}
              </select>
            </div>
            <button className="btn" type="submit" disabled={busy}>Add host</button>
          </form>

          <form className="row" onSubmit={addInstrument} style={{ flexWrap: 'wrap', alignItems: 'flex-end', gap: 10, marginBottom: 12 }}>
            <div className="field" style={{ margin: 0 }}>
              <label>On host</label>
              <select className="input" value={instHost} onChange={(e) => setInstHost(e.target.value)} style={{ minWidth: 160 }}>
                <option value="">Select host…</option>
                {hosts.map((h) => <option key={h.resource_id} value={h.resource_id}>{h.resource_id}</option>)}
              </select>
            </div>
            <div className="field" style={{ margin: 0 }}>
              <label>Instrument slug</label>
              <input className="input" placeholder="ina260" value={instSlug} onChange={(e) => setInstSlug(e.target.value)} style={{ maxWidth: 160 }} />
            </div>
            <div className="field" style={{ margin: 0 }}>
              <label>Model</label>
              <input className="input" placeholder="INA260" value={instModel} onChange={(e) => setInstModel(e.target.value)} style={{ maxWidth: 160 }} />
            </div>
            <div className="field" style={{ margin: 0 }}>
              <label>Driver</label>
              <select className="input" value={instDriver} onChange={(e) => setInstDriver(e.target.value)} style={{ maxWidth: 160 }}>
                <option value="">none</option>
                <option value="ina260">ina260 (I2C)</option>
              </select>
            </div>
            {instDriver === 'ina260' && (
              <>
                <div className="field" style={{ margin: 0 }}>
                  <label>I2C bus</label>
                  <input className="input" type="number" min={0} max={255} value={instBus} onChange={(e) => setInstBus(e.target.value)} style={{ maxWidth: 80 }} />
                </div>
                <div className="field" style={{ margin: 0 }}>
                  <label>Address</label>
                  <input className="input" placeholder="0x40" value={instAddress} onChange={(e) => setInstAddress(e.target.value)} style={{ maxWidth: 90 }}
                    title="0x40-0x4F, set by the A0/A1 pins" />
                </div>
              </>
            )}
            <button className="btn" type="submit" disabled={busy}>Add instrument</button>
          </form>

          <form onSubmit={addChannel} className="stack">
            <div className="row" style={{ flexWrap: 'wrap', alignItems: 'flex-end', gap: 10 }}>
              <div className="field" style={{ margin: 0 }}>
                <label>On instrument</label>
                <select className="input" value={chanInst} onChange={(e) => setChanInst(e.target.value)} style={{ minWidth: 180 }}>
                  <option value="">Select instrument…</option>
                  {instrumentOptions.map((i) => <option key={i} value={i}>{i}</option>)}
                </select>
              </div>
              <div className="field" style={{ margin: 0 }}>
                <label>Channel slug</label>
                <input className="input" placeholder="pi-01-dc" value={chanSlug} onChange={(e) => setChanSlug(e.target.value)} style={{ maxWidth: 160 }} />
              </div>
              <button className="btn" type="submit" disabled={busy}>Add channel</button>
            </div>
            <div className="field" style={{ margin: 0 }}>
              <label>Capability descriptor (JSON)</label>
              <textarea className="input" value={chanCap} onChange={(e) => setChanCap(e.target.value)} spellCheck={false} style={{ minHeight: 160 }} />
            </div>
          </form>
        </div>
      )}
    </div>
    </>
  )
}
