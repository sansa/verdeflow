import { useState } from 'react'
import type { ContainerImage } from '../api/types'
import {
  BODY_METHODS, HTTP_METHODS, newDeploy, newKey, newRequest,
  type DeployDraft, type EnvDraft, type HttpMethod, type LoadTestDraft, type RequestDraft,
} from '../loadTest'
import { Select } from './Select'

/** A machine the service can be deployed on (a host with a device agent). */
export interface MachineChoice { resourceId: string; name: string; ip: string | null; online: boolean }

export interface ChannelChoice {
  channel: string; host: string; kind: string; model: string
  agent?: 'online' | 'offline' // the host's device agent, when it has one
}

function FieldError({ text }: { text?: string }) {
  return text ? <div className="field-error">{text}</div> : null
}

function NumberField({ label, value, onChange, min, max, step, error, width = 100, hint }: {
  label: string; value: number; onChange: (v: number) => void; min?: number; max?: number; step?: number
  error?: string; width?: number; hint?: string
}) {
  return (
    <div className="field" style={{ margin: 0 }}>
      <label title={hint}>{label}</label>
      <input className={`input${error ? ' invalid' : ''}`} type="number" min={min} max={max} step={step} value={Number.isNaN(value) ? '' : value}
        onChange={(e) => onChange(e.target.valueAsNumber)} style={{ width }} />
      <FieldError text={error} />
    </div>
  )
}

function RequestRow({ request, index, share, base, errors, onChange, onRemove, onMove, canRemove, last }: {
  request: RequestDraft; index: number; share: number; base: string; errors: Record<string, string>
  onChange: (r: RequestDraft) => void; onRemove: () => void; onMove: (delta: -1 | 1) => void; canRemove: boolean; last: boolean
}) {
  const [open, setOpen] = useState<'body' | 'headers' | null>(null)
  const set = <K extends keyof RequestDraft>(key: K, value: RequestDraft[K]) => onChange({ ...request, [key]: value })
  const err = (field: string) => errors[`requests.${request.key}.${field}`]
  const takesBody = BODY_METHODS.includes(request.method)
  const hasBody = request.bodyText.trim() !== ''

  function formatBody() {
    try { set('bodyText', JSON.stringify(JSON.parse(request.bodyText), null, 2)) } catch { /* the error is shown already */ }
  }

  return (
    <div className={`request-row${err('body') || err('path') || err('headers') ? ' has-error' : ''}`}>
      <div className="request-main">
        <span className="request-index">{index + 1}</span>
        <input className="input" placeholder="Name (e.g. list owners)" value={request.name}
          onChange={(e) => set('name', e.target.value)} style={{ width: 170 }} aria-label={`Request ${index + 1} name`} />
        <Select<HttpMethod> size="sm" ariaLabel={`Request ${index + 1} method`} value={request.method} style={{ width: 96, minWidth: 96 }}
          onChange={(m) => { set('method', m); if (BODY_METHODS.includes(m) && !hasBody) setOpen('body') }}
          options={HTTP_METHODS.map((m) => ({ value: m, label: m }))} />
        <div className="path-input">
          <span className="path-base" title={base}>{base.replace(/^http:\/\//, '')}/</span>
          <input className={`input${err('path') ? ' invalid' : ''}`} placeholder="api/owners/1" value={request.path}
            onChange={(e) => set('path', e.target.value)} aria-label={`Request ${index + 1} path`} />
        </div>
        <div className="weight-input" title="Relative frequency in the mix">
          <input className={`input${err('weight') ? ' invalid' : ''}`} type="number" min={1} max={100} value={Number.isNaN(request.weight) ? '' : request.weight}
            onChange={(e) => set('weight', e.target.valueAsNumber)} aria-label={`Request ${index + 1} weight`} />
          <span className="muted tiny">{share.toFixed(0)}%</span>
        </div>
        <div className="request-actions">
          <button type="button" className={`btn sm${open === 'body' ? ' active' : ''}${hasBody ? ' set' : ''}`}
            onClick={() => setOpen(open === 'body' ? null : 'body')} title={takesBody ? 'JSON request body' : 'Bodies are usually sent with POST, PUT, or PATCH'}>
            Body{hasBody ? ' ●' : ''}
          </button>
          <button type="button" className={`btn sm${open === 'headers' ? ' active' : ''}${request.headers.length ? ' set' : ''}`}
            onClick={() => setOpen(open === 'headers' ? null : 'headers')}>
            Headers{request.headers.length ? ` (${request.headers.length})` : ''}
          </button>
          <button type="button" className="btn sm ghost" disabled={index === 0} onClick={() => onMove(-1)} aria-label="Move up">↑</button>
          <button type="button" className="btn sm ghost" disabled={last} onClick={() => onMove(1)} aria-label="Move down">↓</button>
          <button type="button" className="btn sm ghost" disabled={!canRemove} onClick={onRemove} aria-label={`Remove request ${index + 1}`}>✕</button>
        </div>
      </div>
      <FieldError text={err('path') || err('weight')} />
      {open === 'body' && (
        <div className="request-detail">
          <div className="spread">
            <label className="muted tiny">JSON body, sent as <code>application/json</code>{!takesBody && ` (unusual for ${request.method})`}</label>
            <div className="row" style={{ gap: 6 }}>
              <button type="button" className="btn sm ghost" onClick={formatBody} disabled={!hasBody}>Format</button>
              <button type="button" className="btn sm ghost" onClick={() => set('bodyText', '')} disabled={!hasBody}>Clear</button>
            </div>
          </div>
          <textarea className={`input${err('body') ? ' invalid' : ''}`} spellCheck={false} placeholder='{"firstName": "Load"}'
            value={request.bodyText} onChange={(e) => set('bodyText', e.target.value)} style={{ minHeight: 110 }} />
          <FieldError text={err('body')} />
        </div>
      )}
      {open === 'headers' && (
        <div className="request-detail">
          {request.headers.length === 0 && <p className="muted tiny" style={{ margin: '0 0 6px' }}>No extra headers. Accept: application/json is sent by default.</p>}
          {request.headers.map((h, i) => (
            <div key={h.key} className="row" style={{ gap: 6, marginBottom: 6 }}>
              <input className="input" placeholder="Header-Name" value={h.name} style={{ width: 200 }} aria-label="Header name"
                onChange={(e) => set('headers', request.headers.map((x, j) => (j === i ? { ...x, name: e.target.value } : x)))} />
              <input className="input" placeholder="value" value={h.value} style={{ flex: 1 }} aria-label="Header value"
                onChange={(e) => set('headers', request.headers.map((x, j) => (j === i ? { ...x, value: e.target.value } : x)))} />
              <button type="button" className="btn sm ghost" aria-label="Remove header"
                onClick={() => set('headers', request.headers.filter((_, j) => j !== i))}>✕</button>
            </div>
          ))}
          <button type="button" className="btn sm" onClick={() => set('headers', [...request.headers, { key: newKey(), name: '', value: '' }])}>
            + Add header
          </button>
          <FieldError text={err('headers')} />
        </div>
      )}
    </div>
  )
}

/**
 * The HTTP load test form (#26): the service under test, the request mix
 * (method, path, JSON body, headers, weight), the load and timing, and what
 * measures it. Every change rebuilds the manifest (loadTest.ts).
 */
export function LoadTestForm({ draft, onChange, channels, errors, images = [], machines = [], loadTags }: {
  draft: LoadTestDraft
  onChange: (d: LoadTestDraft) => void
  channels: ChannelChoice[]
  errors: Record<string, string>
  images?: ContainerImage[]
  machines?: MachineChoice[]
  loadTags?: (image: ContainerImage) => Promise<string[]>
}) {
  const set = <K extends keyof LoadTestDraft>(key: K, value: LoadTestDraft[K]) => onChange({ ...draft, [key]: value })
  const totalWeight = draft.requests.reduce((a, r) => a + (r.weight > 0 ? r.weight : 0), 0) || 1
  const loadsPerRep = draft.profile === 'per_request' ? draft.requests.length : 1
  const runs = draft.repetitions * (loadsPerRep + (draft.baseline ? 1 : 0)) + (draft.seriesWarmupS > 0 ? 1 : 0)
  const perRunS = draft.warmupS + draft.windowS + 15 + draft.cooldownS
  const minutes = Math.max(1, Math.round((runs * perRunS + draft.seriesWarmupS) / 60))

  function updateRequest(i: number, r: RequestDraft) {
    set('requests', draft.requests.map((x, j) => (j === i ? r : x)))
  }
  function move(i: number, delta: -1 | 1) {
    const next = [...draft.requests]
    ;[next[i], next[i + delta]] = [next[i + delta], next[i]]
    set('requests', next)
  }

  return (
    <div className="load-form">
      <section>
        <div className="load-form-title">1 · Service under test</div>
        <div className="row" style={{ flexWrap: 'wrap', alignItems: 'flex-start', gap: 12 }}>
          <div className="field" style={{ margin: 0, flex: '1 1 320px' }}>
            <label>Base URL (http only)</label>
            <input className={`input${errors.targetUrl ? ' invalid' : ''}`} value={draft.targetUrl} placeholder="http://127.0.0.1:9966/petclinic"
              onChange={(e) => set('targetUrl', e.target.value)} />
            <FieldError text={errors.targetUrl} />
          </div>
          {!draft.deploy && (
            <div className="field" style={{ margin: 0 }}>
              <label title="A registry id naming the service under test">Service id</label>
              <input className={`input${errors.target ? ' invalid' : ''}`} value={draft.target} onChange={(e) => set('target', e.target.value)} style={{ width: 230 }} />
              <FieldError text={errors.target} />
            </div>
          )}
          <div className="field" style={{ margin: 0 }}>
            <label title="A registry id naming the host that sends the load">Load generator id</label>
            <input className={`input${errors.loadGenerator ? ' invalid' : ''}`} value={draft.loadGenerator} onChange={(e) => set('loadGenerator', e.target.value)} style={{ width: 230 }} />
            <FieldError text={errors.loadGenerator} />
          </div>
        </div>
        <DeploySection draft={draft} onChange={onChange} errors={errors} images={images} machines={machines} loadTags={loadTags} />
      </section>

      <section>
        <div className="spread">
          <div className="load-form-title">2 · Requests <span className="muted tiny">sent round-robin by weight; each worker sends the next when the previous answers</span></div>
          <button type="button" className="btn sm" onClick={() => set('requests', [...draft.requests, newRequest()])}>+ Add request</button>
        </div>
        <div className="request-head muted tiny" aria-hidden="true">
          <span style={{ width: 22 }} /><span style={{ width: 170 }}>Name</span><span style={{ width: 96 }}>Method</span>
          <span style={{ flex: 1 }}>Path</span><span style={{ width: 104 }}>Weight · share</span><span style={{ width: 232 }} />
        </div>
        {draft.requests.map((r, i) => (
          <RequestRow key={r.key} request={r} index={i} base={draft.targetUrl.replace(/\/+$/, '')}
            share={((r.weight > 0 ? r.weight : 0) / totalWeight) * 100} errors={errors}
            onChange={(next) => updateRequest(i, next)} onRemove={() => set('requests', draft.requests.filter((_, j) => j !== i))}
            onMove={(delta) => move(i, delta)} canRemove={draft.requests.length > 1} last={i === draft.requests.length - 1} />
        ))}
        <FieldError text={errors.requests} />
      </section>

      <section>
        <div className="load-form-title">3 · Load, timing, and measurement</div>
        <div className="row" style={{ flexWrap: 'wrap', alignItems: 'flex-start', gap: 12 }}>
          <div className="field" style={{ margin: 0 }}>
            <label>Load model</label>
            <Select<'fixed' | 'closed'> ariaLabel="Load model" value={draft.loadModel} onChange={(v) => set('loadModel', v)} style={{ width: 200 }}
              options={[
                { value: 'fixed', label: 'Fixed rate', hint: 'The same requests/s in every run: comparable energy per request' },
                { value: 'closed', label: 'Closed loop', hint: 'As fast as the service answers; throughput varies between runs' },
              ]} />
          </div>
          {draft.loadModel === 'fixed' && (
            <NumberField label="Rate (requests/s)" value={draft.rateRps} onChange={(v) => set('rateRps', v)} min={1} max={100000} error={errors.rateRps} width={130}
              hint="Total requests per second across all workers" />
          )}
          <NumberField label={draft.loadModel === 'fixed' ? 'Max in flight' : 'Concurrency'} value={draft.concurrency} onChange={(v) => set('concurrency', v)}
            min={1} max={256} error={errors.concurrency}
            hint={draft.loadModel === 'fixed' ? 'Connections; requests that cannot be sent on time are reported as late' : 'Workers sending in a closed loop, each on one keep-alive connection'} />
          <NumberField label="Timeout (s)" value={draft.timeoutS} onChange={(v) => set('timeoutS', v)} min={0.1} max={120} step={0.5} />
          <NumberField label="Warm-up (s)" value={draft.warmupS} onChange={(v) => set('warmupS', v)} min={0} error={errors.warmupS}
            hint="Untimed load before the window (e.g. JVM warm-up); not measured" />
          <NumberField label="Measured window (s)" value={draft.windowS} onChange={(v) => set('windowS', v)} min={1} error={errors.windowS} width={130}
            hint="The load period that is measured" />
          <NumberField label="Cooldown (s)" value={draft.cooldownS} onChange={(v) => set('cooldownS', v)} min={0} hint="Pause between runs" />
          <NumberField label="Series warm-up (s)" value={draft.seriesWarmupS} onChange={(v) => set('seriesWarmupS', v)} min={0} max={3600} width={130}
            error={errors.seriesWarmupS}
            hint="A prime run before the first measured run, so a freshly started service is warm (JIT, caches). Recorded, excluded from statistics. 0 = none" />
          <NumberField label="Repetitions" value={draft.repetitions} onChange={(v) => set('repetitions', v)} min={1} max={50} error={errors.repetitions} />
          <div className="field" style={{ margin: 0 }}>
            <label>What to measure</label>
            <Select<'mix' | 'per_request'> ariaLabel="What to measure" value={draft.profile} onChange={(v) => set('profile', v)} style={{ width: 230 }}
              options={[
                { value: 'mix', label: 'The whole mix', hint: 'One loaded run per repetition sends every request' },
                { value: 'per_request', label: 'Each request separately', hint: 'One loaded run per request: energy per request type, to find what to optimize' },
              ]} />
          </div>
          <div className="field" style={{ margin: 0 }}>
            <label>Baseline</label>
            <Select<'idle' | 'none'> ariaLabel="Baseline" value={draft.baseline ? 'idle' : 'none'} onChange={(v) => set('baseline', v === 'idle')} style={{ width: 210 }}
              options={[
                { value: 'idle', label: 'Idle baseline per repetition', hint: 'Pairs each loaded run with a no-load run, for net energy' },
                { value: 'none', label: 'No baseline', hint: 'Gross energy only' },
              ]} />
          </div>
          <div className="field" style={{ margin: 0 }}>
            <label>Order</label>
            <Select<'random' | 'alternate'> ariaLabel="Order" value={draft.randomize ? 'random' : 'alternate'} style={{ width: 190 }}
              onChange={(v) => set('randomize', v === 'random')}
              options={[
                { value: 'random', label: `Shuffled (seed ${draft.seed})`, hint: 'Pair order shuffled reproducibly' },
                { value: 'alternate', label: 'Alternating', hint: 'Baseline first, then load first, …' },
              ]} />
          </div>
          <div className="field" style={{ margin: 0 }}>
            <label>Measure with</label>
            <Select ariaLabel="Measure with" value={draft.channel} placeholder="No available channel" style={{ minWidth: 260 }}
              onChange={(v) => {
                const c = channels.find((x) => x.channel === v)
                if (c) onChange({ ...draft, channel: c.channel, collectorHost: c.host, instrumentKind: c.kind })
              }}
              options={channels.map((c) => ({ value: c.channel, label: c.channel.replace(/^reg:channel\//, ''), hint: `${c.model} on ${c.host.replace(/^reg:host\//, '')}${c.agent === 'offline' ? ' · agent offline' : c.agent === 'online' ? ' · agent online' : ''}` }))} />
            <FieldError text={errors.channel} />
          </div>
        </div>
        <p className="muted tiny" style={{ marginBottom: 0 }}>
          Each run: {draft.warmupS} s warm-up, then {draft.windowS} s measured
          {draft.loadModel === 'fixed' ? ` at ${draft.rateRps} requests/s` : ''}. A series is {draft.repetitions} repetition{draft.repetitions === 1 ? '' : 's'} ×
          ({draft.profile === 'per_request' ? `${draft.requests.length} request runs` : 'a loaded run'}{draft.baseline ? ' + an idle baseline' : ''})
          {draft.seriesWarmupS > 0 ? ` after a ${draft.seriesWarmupS} s warm-up run` : ''} = {runs} run{runs === 1 ? '' : 's'}, about {minutes} min.
        </p>
      </section>
    </div>
  )
}

function EnvList({ label, env, onChange }: { label: string; env: EnvDraft[]; onChange: (env: EnvDraft[]) => void }) {
  return (
    <div className="field" style={{ margin: 0, flex: '1 1 100%' }}>
      <label>{label}</label>
      {env.map((e, i) => (
        <div key={e.key} className="row" style={{ gap: 6, marginBottom: 4 }}>
          <input className="input sm" placeholder="NAME" value={e.name} aria-label={`${label} name ${i + 1}`} style={{ width: 220, fontFamily: 'var(--font-mono)' }}
            onChange={(x) => onChange(env.map((y, j) => (j === i ? { ...y, name: x.target.value } : y)))} />
          <input className="input sm" placeholder="value" value={e.value} aria-label={`${label} value ${i + 1}`} style={{ flex: 1 }}
            onChange={(x) => onChange(env.map((y, j) => (j === i ? { ...y, value: x.target.value } : y)))} />
          <button type="button" className="btn sm ghost" aria-label="Remove variable" onClick={() => onChange(env.filter((_, j) => j !== i))}>✕</button>
        </div>
      ))}
      <button type="button" className="btn sm ghost" onClick={() => onChange([...env, { key: newKey(), name: '', value: '' }])}>+ Variable</button>
      <div className="muted tiny">Not for secrets: these are stored in the manifest.</div>
    </div>
  )
}

/**
 * Deploying the service from a project image (#65): the target machine's
 * agent pulls it (pinned by digest when the manifest is saved), starts it with
 * its database, and waits until it answers before the runs start.
 */
function DeploySection({ draft, onChange, errors, images, machines, loadTags }: {
  draft: LoadTestDraft
  onChange: (d: LoadTestDraft) => void
  errors: Record<string, string>
  images: ContainerImage[]
  machines: MachineChoice[]
  loadTags?: (image: ContainerImage) => Promise<string[]>
}) {
  const [tags, setTags] = useState<string[]>([])
  const deploy = draft.deploy
  const setDeploy = (patch: Partial<DeployDraft>) => onChange({ ...draft, deploy: { ...(deploy ?? newDeploy()), ...patch } })
  const machine = machines.find((m) => m.resourceId === draft.target)
  const image = images.find((i) => i.repository === deploy?.repository)

  function pickImage(repository: string) {
    setDeploy({ repository })
    const picked = images.find((i) => i.repository === repository)
    if (picked && loadTags) loadTags(picked).then(setTags).catch(() => setTags([]))
  }

  return (
    <div className="deploy-section">
      <label className="row" style={{ gap: 8, fontSize: 13 }}>
        <input type="checkbox" checked={!!deploy} onChange={(e) => onChange({ ...draft, deploy: e.target.checked ? newDeploy() : null })} />
        Deploy the service with VerdeFlow from a project image
        <span className="muted tiny">(otherwise it must already be running)</span>
      </label>
      {deploy && (
        <div className="row" style={{ flexWrap: 'wrap', alignItems: 'flex-start', gap: 12, marginTop: 10 }}>
          <div className="field" style={{ margin: 0 }}>
            <label>Machine</label>
            <Select ariaLabel="Machine to deploy on" value={machine ? machine.resourceId : ''} placeholder="Pick a machine" style={{ minWidth: 220 }}
              onChange={(v) => {
                const m = machines.find((x) => x.resourceId === v)
                onChange({ ...draft, target: v, ...(m?.ip ? { targetUrl: draft.targetUrl.replace(/^http:\/\/[^/]+/, `http://${m.ip}:${deploy.port}`) } : {}) })
              }}
              options={machines.map((m) => ({ value: m.resourceId, label: m.name, hint: `${m.online ? 'online' : 'offline'}${m.ip ? ` · ${m.ip}` : ''}` }))} />
            {machines.length === 0 && <div className="muted tiny">No machine with an agent yet (Devices page).</div>}
            <FieldError text={errors.target} />
          </div>
          <div className="field" style={{ margin: 0 }}>
            <label>Image</label>
            <Select ariaLabel="Image" value={deploy.repository} placeholder={images.length ? 'Pick an image' : 'No images yet'} style={{ minWidth: 260 }}
              onChange={pickImage} options={images.map((i) => ({ value: i.repository, label: i.name, hint: i.repository }))} />
            <FieldError text={errors['deploy.repository']} />
          </div>
          <div className="field" style={{ margin: 0 }}>
            <label htmlFor="deploy-tag">Tag</label>
            <input id="deploy-tag" className={`input${errors['deploy.tag'] ? ' invalid' : ''}`} list="deploy-tags" value={deploy.tag}
              onChange={(e) => setDeploy({ tag: e.target.value })} style={{ width: 150 }}
              onFocus={() => { if (image && loadTags && tags.length === 0) loadTags(image).then(setTags).catch(() => {}) }} />
            <datalist id="deploy-tags">{tags.map((t) => <option key={t} value={t} />)}</datalist>
            <FieldError text={errors['deploy.tag']} />
          </div>
          <NumberField label="Port" value={deploy.port} min={1} max={65535} onChange={(v) => setDeploy({ port: v })} error={errors['deploy.port']} width={90}
            hint="The port the service listens on, published on the machine" />
          <div className="field" style={{ margin: 0 }}>
            <label htmlFor="deploy-ready" title="An HTTP path that answers 200 once the service is ready; empty waits for the port to open">Ready when (HTTP path)</label>
            <input id="deploy-ready" className={`input${errors['deploy.readinessPath'] ? ' invalid' : ''}`} placeholder="/actuator/health" value={deploy.readinessPath}
              onChange={(e) => setDeploy({ readinessPath: e.target.value })} style={{ width: 210 }} />
            <FieldError text={errors['deploy.readinessPath']} />
          </div>
          <EnvList label="Service environment" env={deploy.env} onChange={(env) => setDeploy({ env })} />

          <div className="field" style={{ margin: 0 }}>
            <label htmlFor="deploy-db">Database image <span className="muted tiny">(optional)</span></label>
            <input id="deploy-db" className={`input${errors['deploy.dbRepository'] ? ' invalid' : ''}`} placeholder="postgres" value={deploy.dbRepository}
              onChange={(e) => setDeploy({ dbRepository: e.target.value })} style={{ width: 200 }} />
            <FieldError text={errors['deploy.dbRepository']} />
          </div>
          {deploy.dbRepository && (
            <>
              <div className="field" style={{ margin: 0 }}>
                <label htmlFor="deploy-db-tag">Database tag</label>
                <input id="deploy-db-tag" className="input" placeholder="16" value={deploy.dbTag} onChange={(e) => setDeploy({ dbTag: e.target.value })} style={{ width: 110 }} />
              </div>
              <div className="field" style={{ margin: 0 }}>
                <label htmlFor="deploy-db-name" title="Its host name for the service, e.g. in a JDBC URL">Host name</label>
                <input id="deploy-db-name" className={`input${errors['deploy.dbName'] ? ' invalid' : ''}`} value={deploy.dbName} onChange={(e) => setDeploy({ dbName: e.target.value })} style={{ width: 100 }} />
                <FieldError text={errors['deploy.dbName']} />
              </div>
              <NumberField label="Added latency (ms)" value={deploy.dbLatencyMs} min={0} max={200} step={0.5} onChange={(v) => setDeploy({ dbLatencyMs: v })}
                error={errors['deploy.dbLatencyMs']} width={110} hint="Round-trip delay added between the service and its database (tc netem), e.g. 1 ms to model a remote database" />
              <EnvList label="Database environment" env={deploy.dbEnv} onChange={(dbEnv) => setDeploy({ dbEnv })} />
            </>
          )}
          <FieldError text={errors['deploy.env']} />
          <p className="muted tiny" style={{ flexBasis: '100%', margin: 0 }}>
            When the manifest is saved, the tags are pinned to image digests. A series first deploys on the machine and starts its runs once the service is ready.
          </p>
        </div>
      )}
    </div>
  )
}
