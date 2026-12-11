import { Link } from 'react-router-dom'
import type { Series } from '../api/types'
import { sentenceCase } from './status'
import { StatusDot } from './StatusDot'

function duration(s: number): string {
  if (s < 90) return `${Math.round(s)} s`
  return `${Math.round(s / 60)} min`
}

/**
 * The manifest's series (#26): the latest one with its progress, one cell per
 * planned run (baseline or load), the run each cell started, and Cancel; and a
 * Run series button with the plan it will execute.
 */
export function SeriesCard({ projectId, series, plannedRuns, perRunS, canRun, busy, onStart, onQueue, onCancel }: {
  projectId: string
  series: Series[]
  plannedRuns: { repetitions: number; baseline: boolean; loadsPerRepetition: number; primeS: number }
  perRunS: number // collector acquisition + cooldown, for an estimate
  canRun: boolean
  busy: boolean
  onStart: () => void
  onQueue: () => void // add to the series queue: it starts once every other series has ended
  onCancel: (series: Series) => void
}) {
  const latest = series[0]
  const active = latest && (latest.state === 'queued' || latest.state === 'pending' || latest.state === 'running')
  const queued = latest?.state === 'queued'
  const total = plannedRuns.repetitions * (plannedRuns.loadsPerRepetition + (plannedRuns.baseline ? 1 : 0)) + (plannedRuns.primeS > 0 ? 1 : 0)

  return (
    <div className="card">
      <div className="spread" style={{ marginBottom: 10 }}>
        <div className="section-title" style={{ margin: 0 }}>Series</div>
        {canRun && !active && (
          <div className="row" style={{ gap: 8 }}>
            <button className="btn sm" disabled={busy} onClick={onQueue}
              title="Waits in the project's series queue and starts on its own once every other series has ended">
              Add to queue
            </button>
            <button className="btn primary sm" disabled={busy} onClick={onStart}
              title="Runs every repetition in order on this host's agents (and the idle baselines, if the manifest asks for them)">
              Run series
            </button>
          </div>
        )}
      </div>
      <p className="muted tiny" style={{ marginTop: 0 }}>
        {plannedRuns.repetitions} repetition{plannedRuns.repetitions === 1 ? '' : 's'}
        {plannedRuns.loadsPerRepetition > 1 ? `, each running ${plannedRuns.loadsPerRepetition} requests separately` : ''}
        {plannedRuns.baseline ? ', each with an idle baseline' : ''}
        {plannedRuns.primeS > 0 ? `, after a ${plannedRuns.primeS} s warm-up run` : ''}: {total} run{total === 1 ? '' : 's'}, about {duration(total * perRunS + plannedRuns.primeS)}.
      </p>
      {!latest ? <p className="muted tiny" style={{ margin: 0 }}>No series yet.</p> : (
        <>
          <div className="row" style={{ gap: 8, marginBottom: 8 }}>
            <StatusDot state={latest.state === 'running' ? 'running' : latest.state} />
            <strong style={{ fontSize: 13, fontWeight: 500 }}>{sentenceCase(latest.state)}</strong>
            <span className="muted tiny">
              {queued ? `#${latest.queue_position ?? '?'} in the series queue · starts when the series ahead of it end` : `${latest.position} of ${latest.total} runs started`}
              {latest.started_at ? ` · started ${new Date(latest.started_at).toLocaleString()}` : ''}
              {latest.cancel_requested && active ? ' · stopping after the current run' : ''}
            </span>
            {active && !latest.cancel_requested && canRun && (
              <button className="btn sm" style={{ marginLeft: 'auto' }} disabled={busy} onClick={() => onCancel(latest)}>{queued ? 'Remove from queue' : 'Cancel'}</button>
            )}
          </div>
          {latest.error && <div className="banner">{latest.error}</div>}
          <div className="series-steps" role="list" aria-label="Series progress">
            {latest.plan.map((step) => {
              const run = latest.runs.find((r) => r.position === step.position)
              const what = step.condition === 'prime' ? 'warm-up (prime) run, not measured for comparison'
                : step.condition === 'baseline' ? 'idle baseline' : step.request_index !== undefined ? `request ${step.request_index + 1}` : 'load'
              const label = `#${step.position} ${what} (repetition ${step.repetition})${run ? `: ${run.state}` : ': not started'}`
              const cell = (
                <>
                  <span className="series-step-kind">{step.condition === 'prime' ? 'P' : step.condition === 'baseline' ? 'B' : step.request_index !== undefined ? `R${step.request_index + 1}` : 'L'}</span>
                  {run ? <StatusDot state={run.state} pulse={run.state === 'active'} label={label} /> : <StatusDot variant="neutral" label={label} />}
                </>
              )
              return run
                ? <Link key={step.position} role="listitem" className="series-step" title={label} to={`/projects/${projectId}/runs/${run.public_id}`}>{cell}</Link>
                : <span key={step.position} role="listitem" className="series-step pending" title={label}>{cell}</span>
            })}
          </div>
          <p className="muted tiny" style={{ marginBottom: 0 }}>P = warm-up (prime) run, L = loaded run, R<i>n</i> = request <i>n</i> on its own, B = idle baseline. Each cell opens its run.</p>
        </>
      )}
    </div>
  )
}
