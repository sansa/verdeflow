import { useCallback, useEffect, useState } from 'react'
import { api, ApiError } from '../api/client'
import type { Deployment } from '../api/types'
import { ago } from './deviceAgent'
import { StatusDot } from './StatusDot'
import type { Variant } from './status'

type Json = Record<string, unknown>

const STATE: Record<Deployment['state'], { variant: Variant; label: string }> = {
  pending: { variant: 'info', label: 'Waiting for the machine' },
  deploying: { variant: 'info', label: 'Deploying' },
  ready: { variant: 'success', label: 'Ready' },
  failed: { variant: 'danger', label: 'Failed' },
  expired: { variant: 'neutral', label: 'Replaced' },
}

const short = (digest: unknown) => (typeof digest === 'string' ? digest.replace(/^sha256:/, '').slice(0, 12) : '—')

/**
 * The manifest's service under test as a pinned image (#65): which images run
 * on which machine, the latest deployments, and deploying it now. A series
 * deploys by itself before its runs.
 */
export function DeploymentCard({ projectId, manifestId, content, canDeploy }: {
  projectId: string
  manifestId: number
  content: Json | undefined
  canDeploy: boolean
}) {
  const target = content?.target as Json | undefined
  const machine = (content?.resources as Json | undefined)?.target as string | undefined
  const [deployments, setDeployments] = useState<Deployment[]>([])
  const [error, setError] = useState<string | null>(null)
  const [busy, setBusy] = useState(false)

  const load = useCallback(() => {
    api.deployments(projectId, manifestId).then((r) => setDeployments(r.deployments)).catch(() => {})
  }, [projectId, manifestId])

  const active = deployments.some((d) => d.state === 'pending' || d.state === 'deploying')
  useEffect(() => {
    load()
    const timer = window.setInterval(() => { if (!document.hidden) load() }, active ? 3000 : 15000)
    return () => window.clearInterval(timer)
  }, [load, active])

  if (!target || typeof target.repository !== 'string') return null
  const deps = (target.dependencies as Json[] | undefined) ?? []
  const latest = deployments[0]

  async function deployNow() {
    setBusy(true); setError(null)
    try { await api.deploy(projectId, manifestId); load() } catch (e) {
      setError(e instanceof ApiError ? ((e.body as { detail?: string })?.detail ?? e.message) : 'Could not deploy.')
    } finally { setBusy(false) }
  }

  return (
    <div className="card">
      <div className="spread">
        <div className="section-title" style={{ margin: 0 }}>Deployment</div>
        {canDeploy && <button className="btn sm" disabled={busy || active} onClick={deployNow}
          title="Deploy the pinned images on the machine now (a series deploys by itself before its runs)">{active ? 'Deploying…' : 'Deploy now'}</button>}
      </div>
      {error && <div className="banner" style={{ marginTop: 8 }}>{error}</div>}
      <dl className="inventory" style={{ marginTop: 10 }}>
        <div><dt>Machine</dt><dd><code>{machine ?? '—'}</code></dd></div>
        <div><dt>Service</dt><dd><code>{target.repository}:{String(target.tag ?? '')}</code> <span className="muted tiny">@{short(target.image_ref)}</span>
          {Array.isArray(target.ports) && <span className="muted tiny"> · port {(target.ports as number[]).join(', ')}</span>}</dd></div>
        {deps.map((d) => (
          <div key={String(d.name)}><dt>{String(d.name)}</dt><dd><code>{String(d.repository)}:{String(d.tag ?? '')}</code> <span className="muted tiny">@{short(d.image_ref)}</span>
            {typeof d.added_latency_ms === 'number' && d.added_latency_ms > 0 && <span className="pill warning" style={{ marginLeft: 6 }}>+{d.added_latency_ms} ms latency</span>}</dd></div>
        ))}
      </dl>
      {latest ? (
        <div style={{ marginTop: 10 }}>
          {deployments.slice(0, 5).map((d) => (
            <div key={d.id} className="device-line" style={{ flexWrap: 'wrap' }}>
              <StatusDot variant={STATE[d.state].variant} label={STATE[d.state].label} pulse={d.state === 'pending' || d.state === 'deploying'} />
              <span>{STATE[d.state].label}</span>
              <span className="muted tiny">{d.series_id ? 'for a series' : 'by hand'} · {ago(d.created_at)}
                {d.finished_at && d.claimed_at ? ` · took ${Math.round((new Date(d.finished_at).getTime() - new Date(d.claimed_at).getTime()) / 1000)} s` : ''}</span>
              {d.error && <div className="participant-error" style={{ flexBasis: '100%', paddingLeft: 18 }}>{d.error}</div>}
              {d.report.logs && (
                <details style={{ flexBasis: '100%', paddingLeft: 18 }}>
                  <summary className="muted tiny">Logs</summary>
                  <pre className="setup-steps">{d.report.logs}</pre>
                </details>
              )}
            </div>
          ))}
        </div>
      ) : <p className="muted tiny" style={{ margin: '10px 0 0' }}>Not deployed yet. A series deploys before its first run.</p>}
    </div>
  )
}
