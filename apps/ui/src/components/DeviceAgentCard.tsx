import { useState } from 'react'
import { api } from '../api/client'
import type { DeviceHost } from '../api/types'
import { useConfirm } from './confirm'
import { ago, agentStatus, inventoryRows, SOURCE_LABELS, SOURCE_TRUST } from './deviceAgent'
import { StatusDot } from './StatusDot'

/**
 * A lab machine and its always-on device agent: online status, what it
 * reported about itself (OS, CPU, memory, board, runtimes), the measurement
 * sources it detected (each can be added as an instrument to measure with),
 * and, for lab operators, its revocable agent tokens.
 */
export function DeviceAgentCard({ host, canManage, busy, act, controlPlane }: {
  host: DeviceHost
  canManage: boolean
  busy: boolean
  act: (fn: () => Promise<unknown>, fallback: string) => Promise<void>
  controlPlane: string
}) {
  const confirm = useConfirm()
  const [issued, setIssued] = useState<{ secret: string } | null>(null)
  const [copied, setCopied] = useState(false)
  const slug = host.resource_id.replace(/^reg:host\//, '')
  const agent = host.agent
  const inv = agent?.inventory ?? {}
  const status = agentStatus(host)
  const sources = inv.sources ?? []
  const added = new Map(host.instruments.filter((i) => i.driver).map((i) => [i.driver as string, i]))
  const activeTokens = (agent?.tokens ?? []).filter((t) => !t.revoked_at)
  const running = agent?.info.running ?? []

  async function createToken() {
    await act(async () => {
      const r = await api.createDeviceToken(slug, `${slug} agent`)
      setIssued({ secret: r.secret })
      setCopied(false)
    }, 'Could not create the agent token.')
  }

  async function revoke(id: string, name: string) {
    if (!(await confirm({ title: `Revoke the token “${name}”?`, message: 'The agent using it stops being able to connect and is given no more runs.', confirmLabel: 'Revoke token', tone: 'danger' }))) return
    await act(() => api.revokeDeviceToken(slug, id), 'Could not revoke the token.')
  }

  async function copy(text: string) {
    try { await navigator.clipboard.writeText(text); setCopied(true) } catch { setCopied(false) }
  }

  return (
    <div className="card device-agent-card">
      <div className="card-head">
        <StatusDot variant={status.variant} label={status.label} pulse={status.variant === 'success'} />
        <span className="title">{inv.hostname || agent?.info.hostname || slug}</span>
        <span className="pill info">{host.role.replace(/_/g, ' ')}</span>
        <span className="muted tiny end" title={agent?.last_seen_at ? `Last heartbeat ${new Date(agent.last_seen_at).toLocaleString()}` : undefined}>
          {status.label}{agent?.last_seen_at ? ` · seen ${ago(agent.last_seen_at)}` : ''}
        </span>
      </div>
      <div className="muted tiny">
        <code>{slug}</code>
        {agent?.info.ip && ` · ${agent.info.ip}`}
        {agent?.info.version && ` · vf-agent ${agent.info.version}`}
        {running.length > 0 && ` · running ${running.map((r) => r.role.replace(/_/g, ' ')).join(', ')}`}
      </div>

      {agent?.inventory_at ? (
        <>
          <dl className="inventory">
            {inventoryRows(inv).map(([k, v]) => (<div key={k}><dt>{k}</dt><dd>{v}</dd></div>))}
          </dl>
          <div className="row muted tiny" style={{ gap: 8 }}>
            <span>Reported {ago(agent.inventory_at)}{agent.refresh_pending ? ' · refresh requested, waiting for the agent' : ''}</span>
            {canManage && (
              <button className="btn sm end" disabled={busy || agent.refresh_pending}
                onClick={() => act(() => api.refreshDevice(slug), 'Could not request a refresh.')}
                title="Ask the agent to report its details and measurement sources again (on its next heartbeat; deferred while it runs a measurement)">
                Refresh
              </button>
            )}
          </div>
        </>
      ) : (
        <p className="muted tiny" style={{ margin: 0 }}>
          {agent?.last_seen_at ? 'Waiting for the agent to report its details.' : 'No device agent has connected yet.'}
        </p>
      )}

      {sources.length > 0 && (
        <div>
          <div className="key-label">Measurement sources</div>
          {sources.map((s) => {
            const instrument = added.get(s.kind)
            return (
              <div key={s.kind} className="device-line" style={{ flexWrap: 'wrap' }}>
                <StatusDot variant={s.available ? 'success' : 'neutral'} label={s.available ? 'Detected' : 'Not found'} pulse={false} />
                <span>{SOURCE_LABELS[s.kind] ?? s.kind}</span>
                {!s.available && <span className="muted tiny">not found</span>}
                <span className="end">
                  {instrument
                    ? <span className="pill success" title={instrument.resource_id}>Instrument added</span>
                    : s.available && canManage && (
                      <button className="btn sm" disabled={busy}
                        onClick={() => act(() => api.commissionSource(slug, s.kind), `Could not add ${SOURCE_LABELS[s.kind] ?? s.kind}.`)}
                        title="Commission it as an instrument on this device, so a manifest can measure with it">
                        Add as instrument
                      </button>
                    )}
                </span>
                <div className="muted tiny" style={{ flexBasis: '100%', paddingLeft: 18 }}>
                  {s.available && SOURCE_TRUST[s.kind] ? `${SOURCE_TRUST[s.kind]} · ${s.detail}` : s.detail}
                </div>
              </div>
            )
          })}
        </div>
      )}

      {canManage && (
        <div>
          <div className="key-label">Agent tokens</div>
          {activeTokens.length === 0 && !issued && (
            <p className="muted tiny" style={{ margin: '0 0 6px' }}>No active token. Create one and install the agent on this device.</p>
          )}
          {activeTokens.map((t) => (
            <div key={t.id} className="device-line">
              <span>{t.name}</span>
              <span className="muted tiny">created {ago(t.created_at)} · last used {ago(t.last_used_at)}</span>
              <button className="btn sm ghost end" disabled={busy} onClick={() => revoke(t.id, t.name)}>Revoke</button>
            </div>
          ))}
          {issued ? (
            <div className="token-reveal">
              <div className="banner info-banner">Copy this token now: it is shown only once. On the device, the installer asks for it.</div>
              <div className="row" style={{ gap: 8 }}>
                <input className="input" readOnly value={issued.secret} onFocus={(e) => e.currentTarget.select()} aria-label="New agent token" />
                <button className="btn sm" type="button" onClick={() => copy(issued.secret)}>{copied ? 'Copied' : 'Copy'}</button>
              </div>
              <pre className="setup-steps">{[
                `# on this machine: copy the agent to the device`,
                `apps/agent/scripts/sync_to_device.sh <user>@<device>`,
                `# on the device: build and install the always-on agent`,
                `cd ~/verdeflow/apps/agent && cargo build --release`,
                `sudo packaging/install-device-agent.sh --control-plane ${controlPlane}`,
              ].join('\n')}</pre>
              <button className="btn sm ghost" type="button" onClick={() => setIssued(null)}>Done</button>
            </div>
          ) : (
            <button className="btn sm" disabled={busy} onClick={createToken} style={{ marginTop: 6 }}>
              {activeTokens.length > 0 ? 'Create another token' : 'Create agent token'}
            </button>
          )}
        </div>
      )}
    </div>
  )
}
