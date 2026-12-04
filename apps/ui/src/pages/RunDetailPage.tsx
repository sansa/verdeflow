import { useCallback, useEffect, useState } from 'react'
import { Link, useParams } from 'react-router-dom'
import { api } from '../api/client'
import type { AgentEvent, Artifact, CoordinationSummary, LoadSummary, Result, Run } from '../api/types'
import { Breadcrumb } from '../components/Breadcrumb'
import { StatusDot } from '../components/StatusDot'
import { StatusPill } from '../components/StatusPill'
import { sentenceCase } from '../components/status'
import { coverageLabel, energyLabel } from '../format'

function seconds(s: number | null | undefined): string {
  if (s === null || s === undefined) return '—'
  return s < 120 ? `${s.toLocaleString(undefined, { maximumFractionDigits: 2 })} s` : `${(s / 60).toFixed(1)} min`
}

/** The run at a glance: state, latest result, and attempt timing. */
function RunStats({ run, results }: { run: Run; results: Result[] }) {
  const latest = [...results].sort((a, b) => a.created_at.localeCompare(b.created_at)).at(-1)
  const attempts = run.attempts ?? []
  const started = attempts.map((a) => a.started_at).filter((t): t is string => !!t).sort()[0]
  const finished = attempts.map((a) => a.finished_at).filter((t): t is string => !!t).sort().at(-1)
  const wall = started && finished ? (new Date(finished).getTime() - new Date(started).getTime()) / 1000 : null
  const lastAttempt = attempts.at(-1)
  return (
    <div className="metric-grid" style={{ marginBottom: 16 }}>
      <div className="metric">
        <div className="key">Run state</div>
        <div className="val row" style={{ fontSize: 16, gap: 8 }}><StatusDot state={run.state} />{sentenceCase(run.state)}</div>
        <div className="sub">Repetition #{run.repetition_index}</div>
      </div>
      <div className="metric">
        <div className="key">Outcome</div>
        <div className="val row" style={{ fontSize: 16, gap: 8 }}>
          {latest ? <><StatusDot state={latest.measurement_outcome} pulse={false} />{sentenceCase(latest.measurement_outcome)}</> : '—'}
        </div>
        <div className="sub">{latest ? latest.measurement_class.replace(/_/g, ' ') : 'no result yet'}</div>
      </div>
      <div className="metric">
        <div className="key">Gross energy</div>
        <div className="val green">{energyLabel(latest?.gross_energy_j)}</div>
        <div className="sub">{latest?.boundary ?? ''}</div>
      </div>
      <div className="metric">
        <div className="key">Mean power</div>
        <div className="val">{typeof latest?.mean_power_w === 'number' ? `${latest.mean_power_w.toFixed(2)} W` : '—'}</div>
        <div className="sub">over the measured window</div>
      </div>
      <div className="metric">
        <div className="key">Window</div>
        <div className="val">{seconds(latest?.window_duration_s)}</div>
        <div className="sub">coverage {latest ? coverageLabel(latest.coverage) : '—'}</div>
      </div>
      {run.condition === 'baseline' && (
        <div className="metric">
          <div className="key">Condition</div>
          <div className="val" style={{ fontSize: 16 }}>Idle baseline</div>
          <div className="sub">the target running, no load</div>
        </div>
      )}
      {typeof run.net_power_w === 'number' && (
        <div className="metric" title="Loaded mean power minus its idle baseline's, over this run's window">
          <div className="key">Net power</div>
          <div className="val">{run.net_power_w.toFixed(2)} W</div>
          <div className="sub">baseline {run.baseline_mean_power_w?.toFixed(2)} W</div>
        </div>
      )}
      {typeof run.net_mj_per_request === 'number' && (
        <div className="metric">
          <div className="key">Net energy / request</div>
          <div className="val green">{run.net_mj_per_request.toFixed(2)} mJ</div>
          <div className="sub">net {run.net_energy_j?.toFixed(1)} J over the window</div>
        </div>
      )}
      <div className="metric">
        <div className="key">Attempts</div>
        <div className="val">{attempts.length}</div>
        <div className="sub">{lastAttempt ? `latest ${lastAttempt.state}` : 'none'}{wall !== null ? ` · ${seconds(wall)} wall` : ''}</div>
      </div>
      {latest?.acquisition_flags && latest.acquisition_flags.some((f) => DISTURBED[f]) && (
        <div className="metric">
          <div className="key">Disturbed</div>
          <div className="val" style={{ fontSize: 13, color: 'var(--text-warning)' }}>
            {latest.acquisition_flags.filter((f) => DISTURBED[f]).map((f) => DISTURBED[f].label).join(', ')}
          </div>
          <div className="sub">{latest.acquisition_flags.filter((f) => DISTURBED[f]).map((f) => DISTURBED[f].why).join(' ')} Partial: not averaged into energy statistics.</div>
        </div>
      )}
      {latest?.quality_flags && latest.quality_flags.length > 0 && (
        <div className="metric">
          <div className="key">Quality flags</div>
          <div className="val" style={{ fontSize: 13 }}>{latest.quality_flags.join(', ')}</div>
        </div>
      )}
    </div>
  )
}

/** Collector flags that mean the host disturbed the run. */
const DISTURBED: Record<string, { label: string; why: string }> = {
  throttled: { label: 'Throttled', why: 'The Pi reported under-voltage, frequency capping, throttling, or its temperature limit around the run.' },
  not_quiet: { label: 'Host not quiet', why: 'The host’s power had not settled when the run started.' },
}

/** What the load generator applied during the measured window. */
function LoadCard({ load, energyJ }: { load: LoadSummary; energyJ: number | null | undefined }) {
  if (load.kind === 'idle') {
    return (
      <p className="muted tiny" style={{ marginTop: 10, marginBottom: 0 }}>
        Load: <strong>idle baseline</strong>: the target ran for {load.duration_s.toFixed(1)} s with no requests sent.
      </p>
    )
  }
  const errors = load.http_errors + load.transport_errors
  const ms = (v: number | null) => (v === null ? '—' : `${v.toFixed(1)} ms`)
  const perRequest = typeof energyJ === 'number' && load.requests > 0 ? (energyJ / load.requests) * 1000 : null
  return (
    <div style={{ marginTop: 12 }}>
      <div className="section-title" style={{ marginBottom: 8 }}>
        Load applied · <span className="muted tiny">{load.concurrency} workers → {load.target} ({load.paths.join(', ')})</span>
      </div>
      <div className="metric-grid">
        <div className="metric"><div className="key">Requests</div><div className="val">{load.requests.toLocaleString()}</div>
          <div className="sub">{load.ok.toLocaleString()} ok{errors > 0 ? ` · ${errors} errors` : ''}</div></div>
        <div className="metric"><div className="key">Throughput</div><div className="val">{load.rps.toFixed(0)}</div><div className="sub">requests / s</div></div>
        <div className="metric"><div className="key">Latency p50</div><div className="val">{ms(load.latency_ms.p50)}</div>
          <div className="sub">p95 {ms(load.latency_ms.p95)} · p99 {ms(load.latency_ms.p99)}</div></div>
        <div className="metric" title="Gross energy over the window divided by the requests sent; it includes the idle baseline.">
          <div className="key">Energy / request</div><div className="val">{perRequest === null ? '—' : `${perRequest.toFixed(2)} mJ`}</div>
          <div className="sub">gross, incl. idle</div></div>
      </div>
      {load.per_request && load.per_request.length > 1 && (
        <table className="table" style={{ marginTop: 10 }}>
          <thead><tr><th>Request</th><th>Method</th><th>Path</th><th style={{ textAlign: 'right' }}>Requests</th>
            <th style={{ textAlign: 'right' }}>Errors</th><th style={{ textAlign: 'right' }}>p50</th><th style={{ textAlign: 'right' }}>p95</th></tr></thead>
          <tbody>
            {load.per_request.map((r) => (
              <tr key={`${r.method} ${r.path} ${r.name}`}>
                <td>{r.name}</td><td><span className="pill">{r.method}</span></td><td><code className="muted tiny">{r.path}</code></td>
                <td style={{ textAlign: 'right' }}>{r.requests.toLocaleString()}</td>
                <td style={{ textAlign: 'right' }}>{(r.http_errors + r.transport_errors).toLocaleString()}</td>
                <td style={{ textAlign: 'right' }}>{ms(r.latency_ms.p50)}</td><td style={{ textAlign: 'right' }}>{ms(r.latency_ms.p95)}</td>
              </tr>
            ))}
          </tbody>
        </table>
      )}
    </div>
  )
}

function ResultCard({ result }: { result: Result }) {
  const physical = result.measurement_class === 'hardware_measured'
  return (
    <div className="card">
      <div className="spread" style={{ marginBottom: 10 }}>
        <div className="row">
          <StatusPill state={result.measurement_outcome} />
          <span className="pill info">{result.measurement_class.replace(/_/g, ' ')}</span>
        </div>
        <span className="muted tiny">{result.analysis_method}@{result.analysis_version}</span>
      </div>
      {!physical && (
        <div className="banner" style={{
          borderColor: 'var(--border-info)', background: 'var(--bg-info)', color: 'var(--text-info)',
        }}>
          Not a commissioned physical measurement ({result.measurement_class.replace(/_/g, ' ')}).
        </div>
      )}
      {/* The headline figures are in the stat cards above; this card is the per-analysis record. */}
      <div className="card-stats">
        <span>Gross energy <strong>{energyLabel(result.gross_energy_j)}</strong></span>
        {typeof result.mean_power_w === 'number' && <span>Mean power <strong>{result.mean_power_w.toFixed(2)} W</strong></span>}
        <span>Coverage <strong>{coverageLabel(result.coverage)}</strong></span>
        <span>Boundary <strong>{result.boundary ?? '—'}</strong></span>
      </div>
      <p className="muted tiny" style={{ marginTop: 10 }}>
        Output digest <code>{result.content_sha256.slice(0, 16)}…</code>
        {result.artifact_id && <> · evidence <code>{result.artifact_id.slice(0, 8)}</code></>}
      </p>
    </div>
  )
}

export function RunDetailPage() {
  const { projectId = '', runId = '' } = useParams()
  const [run, setRun] = useState<Run | null>(null)
  const [results, setResults] = useState<Result[]>([])
  const [artifacts, setArtifacts] = useState<Artifact[]>([])
  const [agentEvents, setAgentEvents] = useState<AgentEvent[]>([])
  const [coordination, setCoordination] = useState<CoordinationSummary[]>([])
  const [projectName, setProjectName] = useState<string | null>(null)
  const [error, setError] = useState<string | null>(null)
  const [executing, setExecuting] = useState(false)

  useEffect(() => {
    api.project(projectId).then((r) => setProjectName(r.project.name)).catch(() => {})
  }, [projectId])

  // The run's manifest and plan, for the breadcrumb back to the manifest page.
  const manifestId = run?.manifest_id
  const [lineage, setLineage] = useState<{ revision: number; planId: string; planTitle: string; canWrite: boolean } | null>(null)
  useEffect(() => {
    if (manifestId === undefined) return
    api.manifest(projectId, manifestId)
      .then(async (m) => {
        const p = await api.plan(projectId, m.manifest.plan_id)
        setLineage({ revision: m.manifest.revision, planId: p.plan.id, planTitle: p.plan.title, canWrite: Boolean(p.plan.can_write) })
      })
      .catch(() => {})
  }, [projectId, manifestId])

  const refresh = useCallback(async () => {
    try {
      const [r, res, arts, evts, coord] = await Promise.all([
        api.run(projectId, runId),
        api.results(projectId, runId).catch(() => ({ results: [] as Result[] })),
        api.artifacts(projectId, runId).catch(() => ({ artifacts: [] as Artifact[] })),
        api.agentEvents(projectId, runId).catch(() => ({ events: [] as AgentEvent[] })),
        api.coordination(projectId, runId).catch(() => ({ attempts: [] as CoordinationSummary[] })),
      ])
      setCoordination(coord.attempts)
      setRun(r.run)
      setResults(res.results)
      setArtifacts(arts.artifacts)
      setAgentEvents(evts.events)
      return r.run.state
    } catch {
      setError('Could not load run.')
      return 'failed'
    }
  }, [projectId, runId])

  useEffect(() => {
    let timer: ReturnType<typeof setTimeout>
    let active = true
    const tick = async () => {
      const state = await refresh()
      if (active && (state === 'pending' || state === 'active')) timer = setTimeout(tick, 2000)
    }
    tick()
    return () => { active = false; clearTimeout(timer) }
  }, [refresh])

  const latestAttempt = run?.attempts?.[run.attempts.length - 1]
  const canExecute = run?.state === 'active' && latestAttempt?.state === 'pending'
  const inProgress = latestAttempt?.state === 'running'

  const execute = useCallback(async () => {
    setExecuting(true)
    setError(null)
    try {
      await api.executeRun(projectId, runId)
      await refresh()
    } catch {
      setError('Could not start the measurement.')
    } finally {
      setExecuting(false)
    }
  }, [projectId, runId, refresh])

  return (
    <>
    <Breadcrumb trail={[
      { label: 'Projects', to: '/projects' },
      { label: projectName ?? 'Project', to: `/projects/${projectId}` },
      ...(lineage && manifestId !== undefined ? [
        { label: lineage.planTitle, to: `/projects/${projectId}/plans/${lineage.planId}` },
        { label: `Manifest #${lineage.revision}`, to: `/projects/${projectId}/manifests/${manifestId}` },
      ] : []),
      { label: `Run ${runId.slice(0, 8)}` },
    ]} />
    <div className="page">
      <div className="spread">
        <h1 className="page-title">Run {runId.slice(0, 8)}</h1>
        <div className="row">
          {lineage?.canWrite && (canExecute || inProgress) && (
            <button className="btn primary" onClick={execute} disabled={!canExecute || executing}>
              {executing || inProgress ? 'Measuring…' : 'Run now'}
            </button>
          )}
          {run && <StatusPill state={run.state} />}
        </div>
      </div>
      <p className="page-sub">
        Repetition #{run?.repetition_index ?? '…'}
        {run?.series_position ? ` · series step ${run.series_position}` : ''}
        {run?.baseline_run_id && <> · compared with idle baseline <Link to={`/projects/${projectId}/runs/${run.baseline_run_id}`}><code>{run.baseline_run_id.slice(0, 8)}</code></Link></>}
        . Workload and measurement outcomes are reported separately.
      </p>
      {error && <div className="banner">{error}</div>}

      {run && <RunStats run={run} results={results} />}

      <div className="card">
        <div className="section-title">Attempts</div>
        {run?.attempts && run.attempts.length > 0 ? (
          <table className="table">
            <thead><tr><th>Seq</th><th>State</th><th>Started</th><th>Finished</th></tr></thead>
            <tbody>
              {run.attempts.map((a) => (
                <tr key={a.public_id}>
                  <td>#{a.sequence}</td>
                  <td><StatusPill state={a.state} /></td>
                  <td className="muted tiny">{a.started_at ? new Date(a.started_at).toLocaleTimeString() : '—'}</td>
                  <td className="muted tiny">{a.finished_at ? new Date(a.finished_at).toLocaleTimeString() : '—'}</td>
                </tr>
              ))}
            </tbody>
          </table>
        ) : <p className="muted tiny">No attempts.</p>}
      </div>

      <div className="section-title" style={{ marginBottom: 12 }}>Results</div>
      {results.length === 0
        ? <div className="card"><p className="muted tiny" style={{ margin: 0 }}>No energy results recorded for this run yet.</p></div>
        : results.map((r) => <ResultCard key={r.public_id} result={r} />)}

      {coordination.filter((c) => c.participants.length > 0).map((c) => (
        <div className="card" key={c.attempt_id}>
          <div className="section-title">Coordination · attempt {c.attempt_id.slice(0, 8)}</div>
          <table className="table">
            <thead><tr><th>Role</th><th>Machine</th><th>Acknowledged</th><th>Started</th><th>Completed</th><th>Clock offset</th><th>Last report</th></tr></thead>
            <tbody>
              {c.participants.flatMap((p) => [(
                <tr key={p.role}>
                  <td>{p.role.replace(/_/g, ' ')}{p.failed && <> <StatusPill state="failed" /></>}</td>
                  <td className="muted tiny">{p.machine_identity}</td>
                  <td>{p.acknowledged ? 'yes' : <span className="muted">no</span>}</td>
                  <td>{p.started ? 'yes' : <span className="muted">no</span>}</td>
                  <td>{p.completed ? 'yes' : <span className="muted">no</span>}</td>
                  <td className="muted tiny">
                    {p.clock ? `${p.clock.offset_s >= 0 ? '+' : ''}${p.clock.offset_s.toFixed(3)} s ± ${p.clock.uncertainty_s === null ? 'unknown' : `${(p.clock.uncertainty_s * 1000).toFixed(1)} ms`}` : '—'}
                  </td>
                  <td className="muted tiny">
                    {p.last_report_at ? new Date(p.last_report_at).toLocaleTimeString() : '—'}
                    {p.heartbeats ? ` · ${p.heartbeats} heartbeat${p.heartbeats === 1 ? '' : 's'}` : ''}
                  </td>
                </tr>
              ), p.error ? (
                <tr key={`${p.role}-error`}>
                  <td colSpan={7} className="participant-error">{p.role.replace(/_/g, ' ')} failed: {p.error}</td>
                </tr>
              ) : null])}
            </tbody>
          </table>
          {c.window && (
            <p className="muted tiny" style={{ marginTop: 10, marginBottom: 0 }}>
              Measured window ({c.window.defined_by === 'load_generator' ? "the load generator's load period" : "target's own start/stop"}, on the control-plane clock):{' '}
              {c.window.complete
                ? <>{new Date(c.window.start_utc ?? '').toLocaleTimeString()} → {new Date(c.window.stop_utc ?? '').toLocaleTimeString()},
                   {' '}{c.window.duration_s?.toFixed(3)} s ± {c.window.uncertainty_s === null ? 'unknown' : `${((c.window.uncertainty_s ?? 0) * 1000).toFixed(1)} ms`}</>
                : <strong>incomplete</strong>}
            </p>
          )}
          {c.load && <LoadCard load={c.load} energyJ={results.at(-1)?.gross_energy_j} />}
        </div>
      ))}

      <div className="card">
        <div className="section-title">Agent activity</div>
        {agentEvents.length === 0 ? (
          <p className="muted tiny">No agent has reported into this run yet.</p>
        ) : (
          <table className="table">
            <thead><tr><th>Time</th><th>Attempt</th><th>Operation</th><th>Outcome</th></tr></thead>
            <tbody>
              {agentEvents.map((e, i) => (
                <tr key={`${e.at}-${i}`}>
                  <td className="muted tiny">{new Date(e.at).toLocaleTimeString()}</td>
                  <td className="muted tiny">{e.attempt_sequence ? `#${e.attempt_sequence}` : '—'}</td>
                  <td>{e.operation}{e.operation === 'progress' && <span className="muted tiny"> (heartbeat)</span>}</td>
                  <td><StatusPill state={e.outcome === 'allowed' ? 'succeeded' : 'failed'} label={e.outcome} /></td>
                </tr>
              ))}
            </tbody>
          </table>
        )}
      </div>

      <div className="card">
        <div className="section-title">Raw evidence</div>
        {artifacts.length === 0 ? <p className="muted tiny">No artifacts.</p> : (
          <table className="table">
            <thead><tr><th>Kind</th><th>State</th><th>ID</th></tr></thead>
            <tbody>
              {artifacts.map((a) => (
                <tr key={a.public_id}>
                  <td>{a.kind}</td>
                  <td><StatusPill state={a.state} /></td>
                  <td><code className="muted">{a.public_id.slice(0, 8)}</code></td>
                </tr>
              ))}
            </tbody>
          </table>
        )}
      </div>
    </div>
    </>
  )
}
