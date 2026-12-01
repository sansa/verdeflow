import { useCallback, useEffect, useMemo, useState } from 'react'
import { useNavigate, useParams } from 'react-router-dom'
import { api, ApiError } from '../api/client'
import type { Manifest, Plan, RunSummary } from '../api/types'
import { Breadcrumb } from '../components/Breadcrumb'
import { StatusPill } from '../components/StatusPill'
import { coverageLabel, energyLabel } from '../format'
import { manifestStats } from '../stats'

function windowOf(manifest: Manifest | null): number | null {
  const method = manifest?.content?.method as { measurement_window_s?: unknown } | undefined
  return typeof method?.measurement_window_s === 'number' ? method.measurement_window_s : null
}

function instrumentOf(manifest: Manifest | null): string | null {
  const measurement = manifest?.content?.measurement as { instruments?: { kind?: string }[] } | undefined
  return measurement?.instruments?.[0]?.kind ?? null
}

function number(value: number | null, digits = 2): string {
  return value === null ? '—' : value.toLocaleString(undefined, { maximumFractionDigits: digits })
}

export function ManifestDetailPage() {
  const { projectId = '', manifestId = '' } = useParams()
  const navigate = useNavigate()
  const id = Number(manifestId)
  const [projectName, setProjectName] = useState<string | null>(null)
  const [manifest, setManifest] = useState<Manifest | null>(null)
  const [plan, setPlan] = useState<Plan | null>(null)
  const [runs, setRuns] = useState<RunSummary[]>([])
  const [error, setError] = useState<string | null>(null)
  const [busy, setBusy] = useState(false)
  const [exporting, setExporting] = useState(false)

  const reportError = useCallback((err: unknown, fallback: string) => {
    setError(err instanceof ApiError ? `${fallback} (${err.message})` : fallback)
  }, [])

  const load = useCallback(async () => {
    try {
      const m = await api.manifest(projectId, id)
      setManifest(m.manifest)
      const [p, r] = await Promise.all([
        api.plan(projectId, m.manifest.plan_id),
        api.runs(projectId, id),
      ])
      setPlan(p.plan)
      setRuns([...r.runs].sort((a, b) => b.repetition_index - a.repetition_index))
    } catch (e) {
      reportError(e, 'Could not load manifest.')
    }
  }, [projectId, id, reportError])

  useEffect(() => {
    api.project(projectId).then((r) => setProjectName(r.project.name)).catch(() => {})
    load()
  }, [projectId, load])

  const windowS = windowOf(manifest)
  const stats = useMemo(() => manifestStats(runs, windowS), [runs, windowS])
  const classes = [...new Set(runs.flatMap((r) => (r.latest_result ? [r.latest_result.measurement_class] : [])))]
  const estimated = classes.some((c) => c !== 'hardware_measured')

  async function accept() {
    setBusy(true); setError(null)
    try { await api.acceptManifest(projectId, id); await load() }
    catch (e) { reportError(e, 'Could not accept manifest.') } finally { setBusy(false) }
  }

  async function discard() {
    if (!manifest || !plan) return
    if (!window.confirm(`Discard draft manifest #${manifest.revision}? This cannot be undone.`)) return
    setBusy(true); setError(null)
    try {
      await api.discardManifest(projectId, id)
      navigate(`/projects/${projectId}/plans/${plan.id}`)
    } catch (e) { reportError(e, 'Could not discard manifest.') } finally { setBusy(false) }
  }

  async function exportRawData() {
    setExporting(true); setError(null)
    try {
      const { blob, filename } = await api.manifestExport(projectId, id)
      const url = URL.createObjectURL(blob)
      const link = document.createElement('a')
      link.href = url
      link.download = filename
      document.body.appendChild(link)
      link.click()
      link.remove()
      URL.revokeObjectURL(url)
    } catch (e) { reportError(e, 'Could not export raw data.') } finally { setExporting(false) }
  }

  async function startRun() {
    setBusy(true); setError(null)
    try {
      const r = await api.startRun(projectId, id)
      navigate(`/projects/${projectId}/runs/${r.run.public_id}`)
    } catch (e) { reportError(e, 'Could not start run.') } finally { setBusy(false) }
  }

  const title = manifest ? `Manifest #${manifest.revision}` : 'Manifest'

  return (
    <>
    <Breadcrumb trail={[
      { label: 'Projects', to: '/projects' },
      { label: projectName ?? 'Project', to: `/projects/${projectId}` },
      { label: plan?.title ?? 'Plan', to: plan ? `/projects/${projectId}/plans/${plan.id}` : `/projects/${projectId}` },
      { label: title },
    ]} />
    <div className="page">
      <div className="spread">
        <div>
          <h1 className="page-title">{plan?.title ?? 'Plan'} · {title}</h1>
          <p className="page-sub">
            {manifest && <StatusPill state={manifest.state} />}{' '}
            {instrumentOf(manifest) && <span className="pill info">{instrumentOf(manifest)}</span>}{' '}
            {windowS !== null && <span className="muted tiny">{windowS} s window</span>}{' '}
            {manifest && <code className="muted tiny">{manifest.content_sha256.slice(0, 12)}</code>}
          </p>
        </div>
        {manifest && (
          <div className="row" style={{ gap: 8 }}>
            <button className="btn" disabled={exporting || runs.length === 0} onClick={exportRawData}
              title="ZIP: manifest.json, runs.csv, and each run's results and retained samples">
              {exporting ? 'Exporting…' : 'Export raw data'}
            </button>
            {plan?.can_write && (manifest.state === 'draft' ? (
              <>
                <button className="btn" onClick={() => navigate(`/projects/${projectId}/plans/${plan.id}?edit=${id}`)}>Edit</button>
                <button className="btn" disabled={busy} onClick={discard}>Discard</button>
                <button className="btn primary" disabled={busy} onClick={accept}
                  title="Freeze this manifest so it can be run. Accepted manifests are immutable.">Accept</button>
              </>
            ) : (
              <>
                <button className="btn" onClick={() => navigate(`/projects/${projectId}/plans/${plan.id}?duplicate=${id}`)}
                  title="Start a new draft from this manifest's content">Duplicate as draft</button>
                <button className="btn primary" disabled={busy} onClick={startRun}>Start run</button>
              </>
            ))}
          </div>
        )}
      </div>
      {error && <div className="banner">{error}</div>}

      <div className="card">
        <div className="section-title">Summary</div>
        {estimated && (
          <div className="banner" style={{
            borderColor: 'var(--border-info)', background: 'var(--bg-info)', color: 'var(--text-info)',
          }}>
            Not a commissioned physical measurement ({classes.map((c) => c.replace(/_/g, ' ')).join(', ')}).
          </div>
        )}
        <div className="metric-grid">
          <div className="metric">
            <div className="key">Runs</div>
            <div className="val">{stats.total}</div>
            <div className="sub">{stats.finished} finished{stats.inProgress > 0 ? ` · ${stats.inProgress} in progress` : ''}</div>
          </div>
          <div className="metric">
            <div className="key">Valid results</div>
            <div className="val">{stats.valid}<span className="muted" style={{ fontSize: 14 }}> / {stats.withResult}</span></div>
            <div className="sub">{stats.partial} partial · {stats.failed} failed</div>
          </div>
          <div className="metric">
            <div className="key">Mean gross energy</div>
            <div className="val green">{energyLabel(stats.meanJ)}</div>
            <div className="sub">{stats.n > 0 ? `over ${stats.n} valid run${stats.n === 1 ? '' : 's'}` : 'no valid runs yet'}</div>
          </div>
          <div className="metric">
            <div className="key">Spread (SD)</div>
            <div className="val">{stats.sdJ === null ? '—' : `± ${number(stats.sdJ)} J`}</div>
            <div className="sub">
              {stats.cvPct !== null ? `CV ${number(stats.cvPct, 1)}% · ` : stats.n === 1 ? 'needs 2+ valid runs · ' : ''}
              {stats.minJ !== null ? `range ${number(stats.minJ)}–${number(stats.maxJ)} J` : ''}
            </div>
          </div>
          <div className="metric">
            <div className="key">Mean power</div>
            <div className="val">{stats.meanW === null ? '—' : `${number(stats.meanW)} W`}</div>
            <div className="sub">{windowS !== null ? `over the ${windowS} s window` : 'window unknown'}</div>
          </div>
        </div>
        <p className="muted tiny" style={{ marginTop: 10, marginBottom: 0 }}>
          Energy statistics use valid runs only; partial and failed runs are counted but not averaged in.
        </p>
      </div>

      <div className="card">
        <div className="section-title">Runs</div>
        {runs.length === 0 ? <p className="muted tiny">No runs yet. Click Start run.</p> : (
          <table className="table">
            <thead>
              <tr><th>Run</th><th>Started</th><th>Run state</th><th>Attempt</th><th>Outcome</th><th>Class</th>
                <th style={{ textAlign: 'right' }}>Gross energy</th><th style={{ textAlign: 'right' }}>Coverage</th></tr>
            </thead>
            <tbody>
              {runs.map((run) => {
                const result = run.latest_result
                return (
                  <tr key={run.public_id} className="clickable"
                    onClick={() => navigate(`/projects/${projectId}/runs/${run.public_id}`)}>
                    <td>#{run.repetition_index} <code className="muted tiny">{run.public_id.slice(0, 8)}</code></td>
                    <td className="muted tiny">{new Date(run.created_at).toLocaleString()}</td>
                    <td><StatusPill state={run.state} /></td>
                    <td>{run.latest_attempt_state ? <StatusPill state={run.latest_attempt_state} /> : <span className="muted">—</span>}</td>
                    <td>{result ? <StatusPill state={result.measurement_outcome} /> : <span className="muted tiny">no result</span>}</td>
                    <td className="muted tiny">{result ? result.measurement_class.replace(/_/g, ' ') : '—'}</td>
                    <td style={{ textAlign: 'right' }}>{energyLabel(result?.gross_energy_j)}</td>
                    <td style={{ textAlign: 'right' }}>{result ? coverageLabel(result.coverage) : '—'}</td>
                  </tr>
                )
              })}
            </tbody>
          </table>
        )}
      </div>

      {manifest?.content && (
        <div className="card">
          <details>
            <summary className="section-title" style={{ cursor: 'pointer' }}>Manifest content</summary>
            <pre className="input" style={{ whiteSpace: 'pre-wrap', marginTop: 8 }}>{JSON.stringify(manifest.content, null, 2)}</pre>
          </details>
        </div>
      )}
    </div>
    </>
  )
}
