import { useState } from 'react'
import { Link } from 'react-router-dom'
import type { Series } from '../api/types'
import { sentenceCase } from './status'
import { StatusDot } from './StatusDot'

function duration(s: number): string {
  if (s < 90) return `${Math.round(s)} s`
  return `${Math.round(s / 60)} min`
}

export interface SeriesNaming { name?: string; label?: string }

/** Inline rename/relabel of a series. */
function SeriesNameEditor({ series, busy, onSave, onClose }: {
  series: Series
  busy: boolean
  onSave: (naming: SeriesNaming) => void
  onClose: () => void
}) {
  const [name, setName] = useState(series.name)
  const [label, setLabel] = useState(series.label ?? '')
  return (
    <form className="row series-name-editor" style={{ gap: 6, flexWrap: 'wrap' }}
      onSubmit={(e) => { e.preventDefault(); onSave({ name, label }) }}>
      <input className="input sm" aria-label="Series name" value={name} maxLength={80} onChange={(e) => setName(e.target.value)} style={{ width: 200 }} />
      <input className="input sm" aria-label="Series label" placeholder="label, e.g. headless" value={label} maxLength={40}
        onChange={(e) => setLabel(e.target.value)} style={{ width: 160 }} />
      <button className="btn sm primary" type="submit" disabled={busy || !name.trim()}>Save</button>
      <button className="btn sm ghost" type="button" onClick={onClose}>Cancel</button>
    </form>
  )
}

/** A series' name, with its label as a tag. */
function SeriesTitle({ series }: { series: Series }) {
  return (
    <>
      <strong style={{ fontSize: 13, fontWeight: 600 }}>{series.name}</strong>
      {series.label && <span className="pill">{series.label}</span>}
    </>
  )
}

/**
 * The manifest's series (#26): the latest one with its progress, one cell per
 * planned run (baseline or load), the run each cell started, and Cancel; a
 * Run series button with the plan it will execute, and an optional name and
 * label for it; and earlier series, each of which can be renamed or relabelled.
 */
export function SeriesCard({ projectId, series, plannedRuns, perRunS, canRun, busy, onStart, onQueue, onCancel, onRename }: {
  projectId: string
  series: Series[]
  plannedRuns: { repetitions: number; baseline: boolean; loadsPerRepetition: number; primeS: number }
  perRunS: number // collector acquisition + cooldown, for an estimate
  canRun: boolean
  busy: boolean
  onStart: (naming: SeriesNaming) => void
  onQueue: (naming: SeriesNaming) => void // add to the series queue: it starts once every other series has ended
  onCancel: (series: Series) => void
  onRename: (series: Series, naming: SeriesNaming) => Promise<void>
}) {
  const latest = series[0]
  const active = latest && (latest.state === 'queued' || latest.state === 'pending' || latest.state === 'running')
  const queued = latest?.state === 'queued'
  const [newName, setNewName] = useState('')
  const [newLabel, setNewLabel] = useState('')
  const [editing, setEditing] = useState<string | null>(null)
  const naming = (): SeriesNaming => ({ name: newName.trim() || undefined, label: newLabel.trim() || undefined })
  const save = async (s: Series, n: SeriesNaming) => { await onRename(s, n); setEditing(null) }
  const total = plannedRuns.repetitions * (plannedRuns.loadsPerRepetition + (plannedRuns.baseline ? 1 : 0)) + (plannedRuns.primeS > 0 ? 1 : 0)

  return (
    <div className="card">
      <div className="spread" style={{ marginBottom: 10 }}>
        <div className="section-title" style={{ margin: 0 }}>Series</div>
        {canRun && !active && (
          <div className="row" style={{ gap: 8 }}>
            <button className="btn sm" disabled={busy} onClick={() => onQueue(naming())}
              title="Waits in the project's series queue and starts on its own once every other series has ended">
              Add to queue
            </button>
            <button className="btn primary sm" disabled={busy} onClick={() => onStart(naming())}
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
      {canRun && !active && (
        <div className="row" style={{ gap: 6, marginBottom: 10, flexWrap: 'wrap' }}>
          <input className="input sm" aria-label="Name of the next series" placeholder={`Name (default: Series ${series.length + 1})`}
            value={newName} maxLength={80} onChange={(e) => setNewName(e.target.value)} style={{ width: 220 }} />
          <input className="input sm" aria-label="Label of the next series" placeholder="Label (optional), e.g. headless"
            value={newLabel} maxLength={40} onChange={(e) => setNewLabel(e.target.value)} style={{ width: 200 }} />
        </div>
      )}
      {!latest ? <p className="muted tiny" style={{ margin: 0 }}>No series yet.</p> : (
        <>
          {editing === latest.id
            ? <SeriesNameEditor series={latest} busy={busy} onSave={(n) => save(latest, n)} onClose={() => setEditing(null)} />
            : (
              <div className="row" style={{ gap: 8, marginBottom: 4 }}>
                <SeriesTitle series={latest} />
                {canRun && <button type="button" className="link-button tiny" onClick={() => setEditing(latest.id)}>Rename</button>}
              </div>
            )}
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
      {series.length > 1 && (
        <details className="earlier-series">
          <summary className="muted tiny">Earlier series ({series.length - 1})</summary>
          <ul>
            {series.slice(1).map((s) => (
              <li key={s.id}>
                {editing === s.id
                  ? <SeriesNameEditor series={s} busy={busy} onSave={(n) => save(s, n)} onClose={() => setEditing(null)} />
                  : (
                    <span className="row" style={{ gap: 8 }}>
                      <StatusDot state={s.state} pulse={false} />
                      <SeriesTitle series={s} />
                      <span className="muted tiny">{sentenceCase(s.state)} · {s.runs.length} of {s.total} runs
                        {s.started_at ? ` · ${new Date(s.started_at).toLocaleDateString()}` : ''}</span>
                      {canRun && <button type="button" className="link-button tiny" onClick={() => setEditing(s.id)}>Rename</button>}
                    </span>
                  )}
              </li>
            ))}
          </ul>
        </details>
      )}
    </div>
  )
}
