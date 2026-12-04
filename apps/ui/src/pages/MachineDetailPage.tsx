import { useCallback, useEffect, useState, type FormEvent } from 'react'
import { useNavigate, useParams } from 'react-router-dom'
import { api, ApiError } from '../api/client'
import type { DeviceHost } from '../api/types'
import { Breadcrumb } from '../components/Breadcrumb'
import { useConfirm } from '../components/confirm'
import {
  ago, availableChannels, hostSlug, inventoryRows, machineName, machineStatus, SOURCE_LABELS, SOURCE_TRUST,
} from '../components/deviceAgent'
import { MachineSetup } from '../components/MachineSetup'
import { Select } from '../components/Select'
import { StatusDot } from '../components/StatusDot'
import { sentenceCase } from '../components/status'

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
const DRIVERS = [
  { value: '', label: 'Generic (no driver)' },
  { value: 'ina260', label: 'TI INA260 (I2C)' },
]

function Metric({ label, value, sub }: { label: string; value: React.ReactNode; sub?: React.ReactNode }) {
  return (
    <div className="metric">
      <div className="key">{label}</div>
      <div className="val" style={{ fontSize: 16 }}>{value}</div>
      {sub && <div className="sub">{sub}</div>}
    </div>
  )
}

/**
 * One machine: its agent's status, the system details it reported, the
 * measurement sources it detected (added as instruments automatically), all
 * its instruments and channels, instruments added by hand, its agent tokens,
 * and decommissioning.
 */
export function MachineDetailPage() {
  const { slug = '' } = useParams()
  const navigate = useNavigate()
  const confirm = useConfirm()
  const [host, setHost] = useState<DeviceHost | null>(null)
  const [canManage, setCanManage] = useState(false)
  const [error, setError] = useState<string | null>(null)
  const [busy, setBusy] = useState(false)
  const [issued, setIssued] = useState<string | null>(null)

  const load = useCallback(async () => {
    try {
      const r = await api.deviceHost(slug)
      setHost(r.host)
      setCanManage(r.can_manage)
    } catch (e) {
      setError(e instanceof ApiError && e.status === 404 ? 'No such machine.' : 'Could not load the machine.')
    }
  }, [slug])

  useEffect(() => {
    load()
    const timer = window.setInterval(() => { if (!document.hidden) load() }, 10_000)
    return () => window.clearInterval(timer)
  }, [load])

  const act = useCallback(async (fn: () => Promise<unknown>, fallback: string) => {
    setBusy(true); setError(null)
    try { await fn(); await load() } catch (e) {
      setError(e instanceof ApiError ? `${fallback} (${e.message})` : fallback)
    } finally { setBusy(false) }
  }, [load])

  if (!host) {
    return (
      <>
      <Breadcrumb trail={[{ label: 'Devices', to: '/devices' }, { label: slug }]} />
      <div className="page">{error ? <div className="banner">{error}</div> : <p className="muted tiny">Loading…</p>}</div>
      </>
    )
  }

  const agent = host.agent
  const inv = agent?.inventory ?? {}
  const status = machineStatus(host)
  const retired = host.state === 'retired'
  const manage = canManage && !retired
  const activeTokens = (agent?.tokens ?? []).filter((t) => !t.revoked_at)
  const running = agent?.info.running ?? []
  const autoByKind = new Map(host.instruments.filter((i) => i.auto && i.driver).map((i) => [i.driver as string, i]))

  async function decommission() {
    if (!(await confirm({
      title: `Decommission ${machineName(host!)}?`,
      message: 'Its agent tokens are revoked (the agent is cut off at its next heartbeat), and the machine and its instruments are retired, so no new run can use them. Its run history is kept. This cannot be undone.',
      confirmLabel: 'Decommission', tone: 'danger',
    }))) return
    await act(() => api.decommissionHost(slug), 'Could not decommission the machine.')
  }

  async function revoke(id: string, name: string) {
    if (!(await confirm({ title: `Revoke the token “${name}”?`, message: 'The agent using it stops being able to connect and is given no more runs.', confirmLabel: 'Revoke token', tone: 'danger' }))) return
    await act(() => api.revokeDeviceToken(slug, id), 'Could not revoke the token.')
  }

  async function createToken() {
    await act(async () => {
      const r = await api.createDeviceToken(slug, `${slug} agent`)
      setIssued(r.secret)
    }, 'Could not create a token.')
  }

  return (
    <>
    <Breadcrumb trail={[{ label: 'Devices', to: '/devices' }, { label: machineName(host) }]} />
    <div className="page">
      <div className="page-head">
        <div className="page-head-text">
          <h1 className="page-title row" style={{ gap: 8 }}>
            <StatusDot variant={status.variant} label={status.label} pulse={status.label === 'Online'} />{machineName(host)}
          </h1>
          <p className="page-sub">
            <code>{host.resource_id}</code> · {host.role.replace(/_/g, ' ')} · {sentenceCase(host.state)}
            {host.created_at && ` · added ${new Date(host.created_at).toLocaleDateString()}`}
          </p>
        </div>
        {manage && (
          <div className="page-actions">
            <button className="btn" disabled={busy || !!agent?.refresh_pending || !agent?.last_seen_at}
              title="Ask the agent to report its details and measurement sources again (on its next heartbeat; deferred while it runs a measurement)"
              onClick={() => act(() => api.refreshDevice(slug), 'Could not request a refresh.')}>
              {agent?.refresh_pending ? 'Refresh requested' : 'Refresh details'}
            </button>
            <button className="btn danger" disabled={busy} onClick={decommission}>Decommission</button>
          </div>
        )}
      </div>
      {error && <div className="banner">{error}</div>}
      {retired && <div className="banner">This machine is decommissioned: its tokens are revoked and its instruments retired. Its run history is kept.</div>}

      <div className="metric-grid" style={{ marginBottom: 16 }}>
        <Metric label="Status" value={status.label} sub={agent?.last_seen_at ? `last heartbeat ${ago(agent.last_seen_at)}` : 'no heartbeat yet'} />
        <Metric label="Agent" value={agent?.info.version ? `vf-agent ${agent.info.version}` : '—'} sub={agent?.info.ip ?? undefined} />
        <Metric label="Running" value={running.length ? running.map((r) => r.role.replace(/_/g, ' ')).join(', ') : 'idle'}
          sub={running.length ? `attempt ${running[0].attempt.slice(0, 8)}` : undefined} />
        <Metric label="Instruments" value={availableChannels(host)} sub="available channels" />
        <Metric label="Details reported" value={agent?.inventory_at ? ago(agent.inventory_at) : 'never'}
          sub={agent?.inventory_at ? new Date(agent.inventory_at).toLocaleString() : undefined} />
      </div>

      <div className="dash-grid">
        <div className="card">
          <div className="section-title">System</div>
          {agent?.inventory_at ? (
            <dl className="inventory">
              {[['Hostname', inv.hostname ?? null] as [string, string | null], ...inventoryRows(inv)]
                .filter((r): r is [string, string] => !!r[1])
                .map(([k, v]) => (<div key={k}><dt>{k}</dt><dd>{v}</dd></div>))}
            </dl>
          ) : (
            <p className="muted tiny" style={{ margin: 0 }}>
              {agent?.last_seen_at ? 'Waiting for the agent to report its details.' : 'No agent has connected yet. Create a token below and install the agent on this machine.'}
            </p>
          )}
        </div>

        <div className="card">
          <div className="section-title">Detected measurement sources</div>
          {(inv.sources ?? []).length === 0 ? (
            <p className="muted tiny" style={{ margin: 0 }}>None reported yet.</p>
          ) : (inv.sources ?? []).map((s) => {
            const instrument = autoByKind.get(s.kind)
            return (
              <div key={s.kind} className="device-line" style={{ flexWrap: 'wrap' }}>
                <StatusDot variant={s.available ? 'success' : 'neutral'} label={s.available ? 'Detected' : 'Not found'} pulse={false} />
                <span>{SOURCE_LABELS[s.kind] ?? s.kind}</span>
                <span className="end">
                  {instrument ? (() => {
                    const state = instrument.channels[0]?.state ?? instrument.state
                    return <span className={`pill${state === 'available' ? ' success' : ''}`} title={instrument.resource_id}>
                      {state === 'available' ? 'Instrument' : `Instrument · ${state}`}
                    </span>
                  })()
                    : s.available ? <span className="muted tiny">added on next report</span>
                    : <span className="muted tiny">not found</span>}
                </span>
                <div className="muted tiny" style={{ flexBasis: '100%', paddingLeft: 18 }}>
                  {s.available && SOURCE_TRUST[s.kind] ? `${SOURCE_TRUST[s.kind]} · ${s.detail}` : s.detail}
                </div>
              </div>
            )
          })}
          <p className="muted tiny" style={{ margin: '8px 0 0' }}>
            Detected sources become instruments automatically; one that stops being detected goes to maintenance until it is back.
          </p>
        </div>
      </div>

      <div className="card">
        <div className="section-title">Instruments</div>
        {host.instruments.length === 0 ? (
          <p className="muted tiny" style={{ margin: 0 }}>No instruments yet.</p>
        ) : (
          <div className="runs-table-wrap">
            <table className="table">
              <thead><tr><th>Instrument</th><th>Channel</th><th>State</th><th>Measures</th><th>Last used</th>{manage && <th></th>}</tr></thead>
              <tbody>
                {host.instruments.flatMap((inst) => (inst.channels.length ? inst.channels : [null]).map((ch, i) => (
                  <tr key={`${inst.resource_id}-${ch?.resource_id ?? 'none'}`}>
                    {i === 0 && (
                      <td rowSpan={Math.max(1, inst.channels.length)}>
                        <div>{inst.model}</div>
                        <div className="muted tiny">
                          <code>{inst.resource_id.replace(/^reg:instrument\//, '')}</code>
                          {' · '}{inst.auto ? 'added automatically' : 'added by hand'}
                          {inst.connection?.address !== undefined && ` · i2c-${inst.connection.i2c_bus} 0x${inst.connection.address.toString(16)}`}
                        </div>
                      </td>
                    )}
                    {ch ? (
                      <>
                        <td><code className="tiny">{ch.resource_id.replace(/^reg:channel\//, '')}</code></td>
                        <td><span className="row" style={{ gap: 6 }}><StatusDot state={ch.state} pulse={false} />{sentenceCase(ch.state)}</span></td>
                        <td className="muted tiny">{[ch.measurement_class, ch.observable, ch.boundary].filter(Boolean).map((s) => s!.replace(/_/g, ' ')).join(' · ')}</td>
                        <td className="muted tiny">{ch.last_seen_at ? ago(ch.last_seen_at) : 'never'}</td>
                        {manage && (
                          <td style={{ textAlign: 'right' }}>
                            {(NEXT_STATES[ch.state] ?? []).map((st) => (
                              <button key={st} className="btn sm ghost" disabled={busy}
                                onClick={() => act(() => api.transitionChannel(ch.resource_id, st), `Could not move the channel to ${st}.`)}>
                                {st === 'available' ? 'Make available' : sentenceCase(st)}
                              </button>
                            ))}
                          </td>
                        )}
                      </>
                    ) : (
                      <td colSpan={manage ? 5 : 4} className="muted tiny">No channels yet: add one below.</td>
                    )}
                  </tr>
                )))}
              </tbody>
            </table>
          </div>
        )}
      </div>

      {manage && <ManualInstrument host={host} busy={busy} act={act} />}

      {canManage && (
        <div className="card">
          <div className="section-title">Agent tokens</div>
          {(agent?.tokens ?? []).length === 0 && <p className="muted tiny" style={{ margin: '0 0 8px' }}>No tokens yet.</p>}
          {(agent?.tokens ?? []).map((t) => (
            <div key={t.id} className="device-line">
              <StatusDot variant={t.revoked_at ? 'neutral' : 'success'} label={t.revoked_at ? 'Revoked' : 'Active'} pulse={false} />
              <span>{t.name}</span>
              <span className="muted tiny">
                created {ago(t.created_at)} · last used {ago(t.last_used_at)}{t.revoked_at ? ` · revoked ${ago(t.revoked_at)}` : ''}
              </span>
              {!t.revoked_at && manage && <button className="btn sm ghost end" disabled={busy} onClick={() => revoke(t.id, t.name)}>Revoke</button>}
            </div>
          ))}
          {issued ? (
            <>
              <MachineSetup secret={issued} />
              <button className="btn sm" style={{ marginTop: 8 }} onClick={() => setIssued(null)}>Done</button>
            </>
          ) : manage && (
            <button className="btn sm" style={{ marginTop: 8 }} disabled={busy} onClick={createToken}>
              {activeTokens.length ? 'Create another token' : 'Create agent token'}
            </button>
          )}
        </div>
      )}
      {!canManage && <p className="muted tiny">Adding instruments, tokens, and decommissioning are restricted to lab operators.</p>}
      {retired && <button className="btn sm ghost" onClick={() => navigate('/devices')}>Back to machines</button>}
    </div>
    </>
  )
}

/** Adds an instrument by hand (e.g. an external meter wired to this machine), then its channel. */
function ManualInstrument({ host, busy, act }: {
  host: DeviceHost
  busy: boolean
  act: (fn: () => Promise<unknown>, fallback: string) => Promise<void>
}) {
  const slug = hostSlug(host)
  const [instSlug, setInstSlug] = useState('')
  const [model, setModel] = useState('')
  const [serial, setSerial] = useState('')
  const [driver, setDriver] = useState('')
  const [bus, setBus] = useState('1')
  const [address, setAddress] = useState('0x40')
  const [chanInst, setChanInst] = useState('')
  const [chanSlug, setChanSlug] = useState('')
  const [capability, setCapability] = useState(DEFAULT_CAPABILITY)
  const [capError, setCapError] = useState<string | null>(null)

  async function addInstrument(e: FormEvent) {
    e.preventDefault()
    if (!instSlug.trim() || !model.trim()) return
    const connection = driver === 'ina260'
      ? { i2c_bus: Number(bus), address: Number.parseInt(address, address.trim().toLowerCase().startsWith('0x') ? 16 : 10) }
      : undefined
    await act(() => api.createInstrument(host.resource_id, instSlug.trim(), model.trim(), serial.trim() || undefined, driver || undefined, connection),
      'Could not add the instrument.')
    setChanInst(`reg:instrument/${instSlug.trim()}`)
    setInstSlug(''); setModel(''); setSerial('')
  }

  async function addChannel(e: FormEvent) {
    e.preventDefault()
    if (!chanInst || !chanSlug.trim()) return
    let parsed: unknown
    try { parsed = JSON.parse(capability); setCapError(null) } catch { setCapError('The capability is not valid JSON.'); return }
    await act(() => api.createChannel(chanInst, chanSlug.trim(), parsed), 'Could not add the channel.')
    setChanSlug('')
  }

  return (
    <div className="card" style={{ background: 'var(--bg-secondary)' }}>
      <div className="section-title">Add an instrument by hand</div>
      <p className="muted tiny" style={{ marginTop: -6 }}>
        For a meter the agent cannot detect, such as an external power meter wired to this machine. Add the instrument, then its channel; a channel is usable once it is made available.
      </p>
      <form className="row" onSubmit={addInstrument} style={{ flexWrap: 'wrap', alignItems: 'flex-end', gap: 10, marginBottom: 14 }}>
        <div className="field" style={{ margin: 0 }}>
          <label htmlFor="mi-slug">Instrument id</label>
          <input id="mi-slug" className="input" placeholder={`${slug}-otii`} value={instSlug} onChange={(e) => setInstSlug(e.target.value)} style={{ maxWidth: 170 }} />
        </div>
        <div className="field" style={{ margin: 0 }}>
          <label htmlFor="mi-model">Model</label>
          <input id="mi-model" className="input" placeholder="Otii Arc Pro" value={model} onChange={(e) => setModel(e.target.value)} style={{ maxWidth: 170 }} />
        </div>
        <div className="field" style={{ margin: 0 }}>
          <label htmlFor="mi-serial">Serial</label>
          <input id="mi-serial" className="input" value={serial} onChange={(e) => setSerial(e.target.value)} style={{ maxWidth: 130 }} />
        </div>
        <div className="field" style={{ margin: 0 }}>
          <label>Driver</label>
          <Select ariaLabel="Driver" value={driver} onChange={setDriver} options={DRIVERS} style={{ width: 170 }} />
        </div>
        {driver === 'ina260' && (
          <>
            <div className="field" style={{ margin: 0 }}>
              <label htmlFor="mi-bus">I2C bus</label>
              <input id="mi-bus" className="input" value={bus} onChange={(e) => setBus(e.target.value)} style={{ maxWidth: 70 }} />
            </div>
            <div className="field" style={{ margin: 0 }}>
              <label htmlFor="mi-address">Address</label>
              <input id="mi-address" className="input" value={address} onChange={(e) => setAddress(e.target.value)} style={{ maxWidth: 80 }} />
            </div>
          </>
        )}
        <button className="btn" type="submit" disabled={busy || !instSlug.trim() || !model.trim()}>Add instrument</button>
      </form>

      <form onSubmit={addChannel}>
        <div className="row" style={{ flexWrap: 'wrap', alignItems: 'flex-end', gap: 10, marginBottom: 8 }}>
          <div className="field" style={{ margin: 0 }}>
            <label>On instrument</label>
            <Select ariaLabel="On instrument" value={chanInst} onChange={setChanInst} placeholder="Select…" style={{ minWidth: 220 }}
              options={host.instruments.map((i) => ({ value: i.resource_id, label: i.resource_id.replace(/^reg:instrument\//, ''), hint: i.model }))} />
          </div>
          <div className="field" style={{ margin: 0 }}>
            <label htmlFor="mc-slug">Channel id</label>
            <input id="mc-slug" className="input" placeholder={`${slug}-otii-main`} value={chanSlug} onChange={(e) => setChanSlug(e.target.value)} style={{ maxWidth: 190 }} />
          </div>
          <button className="btn" type="submit" disabled={busy || !chanInst || !chanSlug.trim()}>Add channel</button>
        </div>
        <div className="field" style={{ margin: 0 }}>
          <label htmlFor="mc-cap">Capability (what the channel measures)</label>
          <textarea id="mc-cap" className="input" rows={9} value={capability} onChange={(e) => setCapability(e.target.value)}
            />
          {capError && <div className="field-error">{capError}</div>}
        </div>
      </form>
    </div>
  )
}
