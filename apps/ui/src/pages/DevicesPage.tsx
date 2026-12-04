import { useCallback, useEffect, useState, type FormEvent } from 'react'
import { api, ApiError } from '../api/client'
import type { DeviceChannel, DeviceHost } from '../api/types'
import { Breadcrumb } from '../components/Breadcrumb'
import { DeviceAgentCard } from '../components/DeviceAgentCard'
import { StatusDot } from '../components/StatusDot'
import { CHANNEL_LEGEND, deviceStatus, sentenceCase } from '../components/status'
import { StatusLegend } from '../components/StatusLegend'
import { Select } from '../components/Select'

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
  // Device agents heartbeat every ~10 s: keep their online status and any
  // requested refresh current while the page is open.
  useEffect(() => {
    const timer = window.setInterval(() => { if (!document.hidden) refresh() }, 10_000)
    return () => window.clearInterval(timer)
  }, [refresh])
  // Where a device agent reaches this control plane (the API port on this host).
  const controlPlane = `${window.location.hostname === 'localhost' ? '<this-machine-ip>' : window.location.hostname}:3000`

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

      {hosts.length > 0 && (
        <>
        <div className="section-title">Machines</div>
        <div className="card-grid wide">
          {hosts.filter((host) => host.state !== 'retired').map((host) => (
            <DeviceAgentCard key={host.resource_id} host={host} canManage={canManage} busy={busy} act={run} controlPlane={controlPlane} />
          ))}
        </div>
        <div className="section-title">Instruments</div>
        </>
      )}

      {hosts.length === 0 ? (
        <div className="card"><p className="muted tiny" style={{ margin: 0 }}>No devices commissioned yet.</p></div>
      ) : (
        <>
        <StatusLegend items={CHANNEL_LEGEND} title="Channel status" />
        <div className="card-grid wide">
          {hosts.flatMap((host) => host.instruments.map((inst) => {
            const status = deviceStatus(inst.channels.map((c) => c.state))
            return (
              <div className="card" key={inst.resource_id}>
                <div className="card-head">
                  <StatusDot variant={status.variant} label={status.label} pulse={false} />
                  <span className="title" title={inst.model}>{inst.model}</span>
                  {inst.connection?.address !== undefined && (
                    <span className="pill info end">i2c-{inst.connection.i2c_bus} · 0x{inst.connection.address.toString(16).padStart(2, '0')}</span>
                  )}
                </div>
                <div className="muted tiny">
                  <code>{inst.resource_id.replace(/^reg:instrument\//, '')}</code>{inst.serial ? ` · ${inst.serial}` : ''}
                  {' · on '}<span title={`Host role: ${host.role.replace(/_/g, ' ')}`}>{host.resource_id.replace(/^reg:host\//, '')}</span>
                </div>
                <div>
                  {inst.channels.length === 0 && <p className="muted tiny" style={{ margin: 0 }}>No channels.</p>}
                  {inst.channels.map((ch) => (
                    <div key={ch.resource_id} className="device-line" style={{ flexWrap: 'wrap' }}>
                      <StatusDot state={ch.state} pulse={false} />
                      <code>{ch.resource_id.replace(/^reg:channel\//, '')}</code>
                      <span className="muted tiny">{sentenceCase(ch.state)}</span>
                      <span className="muted tiny" style={{ marginLeft: 'auto' }}
                        title={ch.last_seen_by ? `Last agent contact from ${ch.last_seen_by}` : 'Last agent contact'}>
                        {ch.last_seen_at ? `seen ${lastSeen({ ...ch, last_seen_by: null })}` : 'never seen'}
                      </span>
                      <div className="muted tiny" style={{ flexBasis: '100%', paddingLeft: 18 }}>
                        {[ch.measurement_class, ch.observable, ch.boundary].filter(Boolean).join(' · ') || '—'}
                      </div>
                      {canManage && (NEXT_STATES[ch.state] ?? []).length > 0 && (
                        <div className="row" style={{ flexBasis: '100%', paddingLeft: 18, gap: 6 }}>
                          {(NEXT_STATES[ch.state] ?? []).map((st) => (
                            <button key={st} className="btn sm" disabled={busy}
                              onClick={() => run(() => api.transitionChannel(ch.resource_id, st), `Could not move channel to ${st}.`)}>
                              {st === 'available' ? 'Commission' : st}
                            </button>
                          ))}
                        </div>
                      )}
                    </div>
                  ))}
                </div>
              </div>
            )
          }))}
        </div>
        </>
      )}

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
              <Select ariaLabel="Role" value={hostRole} onChange={setHostRole} style={{ width: 150 }}
                options={HOST_ROLES.map((r) => ({ value: r, label: r.replace(/_/g, ' ') }))} />
            </div>
            <button className="btn" type="submit" disabled={busy}>Add host</button>
          </form>

          <form className="row" onSubmit={addInstrument} style={{ flexWrap: 'wrap', alignItems: 'flex-end', gap: 10, marginBottom: 12 }}>
            <div className="field" style={{ margin: 0 }}>
              <label>On host</label>
              <Select ariaLabel="On host" value={instHost} onChange={setInstHost} placeholder="Select host…" style={{ minWidth: 200 }}
                options={hosts.map((h) => ({ value: h.resource_id, label: h.resource_id.replace(/^reg:host\//, ''), hint: h.role.replace(/_/g, ' ') }))} />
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
              <Select ariaLabel="Driver" value={instDriver} onChange={setInstDriver} style={{ width: 160 }}
                options={[
                  { value: '', label: 'none', hint: 'Software or manual instrument' },
                  { value: 'ina260', label: 'ina260 (I2C)', hint: 'TI INA260 current/voltage sensor' },
                ]} />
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
                <Select ariaLabel="On instrument" value={chanInst} onChange={setChanInst} placeholder="Select instrument…" style={{ minWidth: 220 }}
                  options={instrumentOptions.map((i) => ({ value: i, label: i.replace(/^reg:instrument\//, '') }))} />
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
