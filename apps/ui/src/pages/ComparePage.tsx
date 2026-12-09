import { useEffect, useMemo, useState } from 'react'
import { Link, useParams, useSearchParams } from 'react-router-dom'
import { api, ApiError } from '../api/client'
import type { Manifest, Plan, RunSummary } from '../api/types'
import { Breadcrumb } from '../components/Breadcrumb'
import { Select } from '../components/Select'
import { compareMetric, compareRequests, fingerprint, hasMixData, METRICS, requestHeadline, type MetricComparison, type Verdict } from '../compare'
import type { Difference, Summary } from '../stats'

const VERDICTS: Record<Verdict, { label: string; cls: string }> = {
  better: { label: 'B better', cls: 'pill success' },
  worse: { label: 'B worse', cls: 'pill danger' },
  no_difference: { label: 'No clear difference', cls: 'pill' },
  insufficient: { label: 'Needs 2+ runs each', cls: 'pill' },
}

function fmt(v: number | null | undefined, digits: number) {
  return v === null || v === undefined ? '—' : v.toLocaleString(undefined, { minimumFractionDigits: digits, maximumFractionDigits: digits })
}

function Cell({ s, digits, unit }: { s: Summary | null; digits: number; unit: string }) {
  if (!s || s.mean === null) return <span className="muted">—</span>
  return (
    <>
      <strong>{fmt(s.mean, digits)}</strong> <span className="muted tiny">{unit}</span>
      <div className="muted tiny">{s.sd !== null ? `SD ${fmt(s.sd, digits)} · ` : ''}n={s.n}</div>
    </>
  )
}

function DiffCell({ d, digits, unit }: { d: Difference | null; digits: number; unit: string }) {
  if (!d) return <span className="muted">—</span>
  const sign = (v: number) => (v > 0 ? '+' : '')
  return (
    <>
      <strong>{sign(d.diff)}{fmt(d.diff, digits)}</strong> <span className="muted tiny">{unit}</span>
      {d.pct !== null && <span className="muted tiny"> ({sign(d.pct)}{d.pct.toFixed(1)}%)</span>}
      <div className="muted tiny">95% CI {sign(d.lo)}{fmt(d.lo, digits)} to {sign(d.hi)}{fmt(d.hi, digits)} · p={d.p < 0.001 ? '<0.001' : d.p.toFixed(3)}</div>
    </>
  )
}

/** The headline sentence for net energy per request. */
function headline(c: MetricComparison | undefined): string | null {
  if (!c) return null
  if (c.verdict === 'insufficient') return 'Run at least two loaded runs with idle baselines on each side to compare net energy per request.'
  const d = c.diff!
  const pct = (v: number) => `${Math.abs(v).toFixed(1)}%`
  const range = d.pct !== null && c.a.mean ? `95% CI ${((d.lo / c.a.mean) * 100).toFixed(1)}% to ${((d.hi / c.a.mean) * 100).toFixed(1)}%` : ''
  if (c.verdict === 'no_difference') {
    return `No clear difference in net energy per request: B is ${d.diff < 0 ? 'lower' : 'higher'} by ${d.pct !== null ? pct(d.pct) : fmt(Math.abs(d.diff), 3) + ' mJ'}, but the interval includes zero (${range}).`
  }
  return `B uses ${d.pct !== null ? pct(d.pct) : ''} ${d.diff < 0 ? 'less' : 'more'} energy per request than A (${range}).`
}

/**
 * A/B comparison of two manifests (#26): every metric's per-run values on each
 * side, the difference B − A with its 95% confidence interval (Welch), and a
 * verdict only when the interval excludes zero. With per-request profiles on
 * both sides, each request type is compared too.
 */
export function ComparePage() {
  const { projectId = '' } = useParams()
  const [params, setParams] = useSearchParams()
  const a = params.get('a') ?? ''
  const b = params.get('b') ?? ''
  const [projectName, setProjectName] = useState<string | null>(null)
  const [manifests, setManifests] = useState<Manifest[]>([])
  const [plans, setPlans] = useState<Plan[]>([])
  const [sides, setSides] = useState<{ a: { m: Manifest; runs: RunSummary[] } | null; b: { m: Manifest; runs: RunSummary[] } | null }>({ a: null, b: null })
  const [error, setError] = useState<string | null>(null)

  useEffect(() => {
    api.project(projectId).then((r) => setProjectName(r.project.name)).catch(() => {})
    Promise.all([api.manifests(projectId), api.plans(projectId)])
      .then(([m, p]) => { setManifests(m.manifests.filter((x) => x.state === 'accepted')); setPlans(p.plans) })
      .catch((e) => setError(e instanceof ApiError ? `Could not load manifests (${e.message}).` : 'Could not load manifests.'))
  }, [projectId])

  useEffect(() => {
    let cancelled = false
    const side = async (id: string) => {
      if (!id) return null
      const [m, r] = await Promise.all([api.manifest(projectId, Number(id)), api.runs(projectId, Number(id))])
      return { m: m.manifest, runs: r.runs }
    }
    Promise.all([side(a), side(b)])
      .then(([x, y]) => { if (!cancelled) setSides({ a: x, b: y }) })
      .catch(() => { if (!cancelled) setError('Could not load runs.') })
    return () => { cancelled = true }
  }, [projectId, a, b])

  const planTitle = (m: Manifest) => plans.find((p) => p.id === m.plan_id)?.title ?? 'Plan'
  const options = manifests.map((m) => ({ value: String(m.id), label: `${planTitle(m)} · #${m.revision}` }))
  const choose = (key: 'a' | 'b', v: string) => { const next = new URLSearchParams(params); next.set(key, v); setParams(next) }

  const rows = useMemo(() => (sides.a && sides.b ? METRICS.map((m) => compareMetric(m, sides.a!.runs, sides.b!.runs)) : []), [sides])
  const requests = useMemo(() => (sides.a && sides.b ? compareRequests(sides.a.runs, sides.b.runs) : []), [sides])
  const fa = sides.a ? fingerprint(sides.a.m.content) : null
  const fb = sides.b ? fingerprint(sides.b.m.content) : null
  const mismatches = fa && fb ? (['instrument', 'loadModel', 'windowS', 'profile'] as const).filter((k) => fa[k] !== fb[k]) : []
  // Per-request profiles have no whole-mix runs: their comparison is the
  // request-type table, so the empty mix table and its banner are not shown.
  const showMix = hasMixData(rows) || requests.length === 0
  const head = showMix ? headline(rows.find((r) => r.metric.key === 'net_mj')) : requestHeadline(requests)

  return (
    <>
    <Breadcrumb trail={[{ label: 'Projects', to: '/projects' }, { label: projectName ?? 'Project', to: `/projects/${projectId}` }, { label: 'Compare' }]} />
    <div className="page">
      <h1 className="page-title">Compare manifests</h1>
      <p className="page-sub">A is the reference, B the candidate. Differences are B − A, with 95% confidence intervals (Welch's t-test) over each side's runs.</p>
      {error && <div className="banner">{error}</div>}

      <div className="card compare-pick">
        <div className="field" style={{ margin: 0 }}>
          <label>A · reference</label>
          <Select ariaLabel="Manifest A" value={a} onChange={(v) => choose('a', v)} placeholder="Choose a manifest…" options={options} style={{ minWidth: 340 }} />
        </div>
        <span className="muted" aria-hidden="true">vs</span>
        <div className="field" style={{ margin: 0 }}>
          <label>B · candidate</label>
          <Select ariaLabel="Manifest B" value={b} onChange={(v) => choose('b', v)} placeholder="Choose a manifest…" options={options} style={{ minWidth: 340 }} />
        </div>
      </div>

      {fa && fb && (
        <>
          {mismatches.length > 0 && (
            <div className="banner">
              These manifests differ in {mismatches.map((k) => ({ instrument: 'instrument', loadModel: 'load model or rate', windowS: 'window', profile: 'what is measured' }[k])).join(', ')}:
              differences may come from the setup, not the system under test.
            </div>
          )}
          {head && <div className="card compare-headline">{head}</div>}

          {showMix && <div className="card" style={{ padding: 0 }}>
            <table className="table">
              <thead>
                <tr><th>Metric</th>
                  <th><Link to={`/projects/${projectId}/manifests/${a}`}>A</Link> <span className="muted tiny">{planTitle(sides.a!.m)} #{sides.a!.m.revision}</span></th>
                  <th><Link to={`/projects/${projectId}/manifests/${b}`}>B</Link> <span className="muted tiny">{planTitle(sides.b!.m)} #{sides.b!.m.revision}</span></th>
                  <th>B − A</th><th>Verdict</th></tr>
              </thead>
              <tbody>
                {rows.map((r) => (
                  <tr key={r.metric.key}>
                    <td>{r.metric.label} <span className="muted tiny">({r.metric.better} is better)</span></td>
                    <td><Cell s={r.a} digits={r.metric.digits} unit={r.metric.unit} /></td>
                    <td><Cell s={r.b} digits={r.metric.digits} unit={r.metric.unit} /></td>
                    <td><DiffCell d={r.diff} digits={r.metric.digits} unit={r.metric.unit} /></td>
                    <td><span className={VERDICTS[r.verdict].cls}>{VERDICTS[r.verdict].label}</span></td>
                  </tr>
                ))}
              </tbody>
            </table>
          </div>}

          {requests.length > 0 && (
            <div className="card" style={{ padding: 0 }}>
              <div className="section-title" style={{ padding: '14px 16px 0' }}>Net energy per request type</div>
              {!showMix && (
                <p className="muted tiny" style={{ padding: '0 16px', margin: '4px 0 0' }}>
                  Both manifests measure each request on its own against an idle baseline, so they are compared per request type.
                </p>
              )}
              <table className="table">
                <thead><tr><th>Request</th><th>A</th><th>B</th><th>B − A</th><th>Verdict</th></tr></thead>
                <tbody>
                  {requests.map((r) => (
                    <tr key={`${r.method} ${r.path} ${r.name}`}>
                      <td>{r.name}<div className="muted tiny">{r.method && <span className="pill" style={{ marginRight: 6 }}>{r.method}</span>}<code>{r.path}</code></div></td>
                      <td><Cell s={r.a} digits={3} unit="mJ" /></td>
                      <td><Cell s={r.b} digits={3} unit="mJ" /></td>
                      <td><DiffCell d={r.diff} digits={3} unit="mJ" /></td>
                      <td>{r.a && r.b ? <span className={VERDICTS[r.verdict].cls}>{VERDICTS[r.verdict].label}</span> : <span className="muted tiny">only in {r.a ? 'A' : 'B'}</span>}</td>
                    </tr>
                  ))}
                </tbody>
              </table>
            </div>
          )}

          <div className="card">
            <div className="section-title">Setup</div>
            <table className="table">
              <thead><tr><th /><th>A</th><th>B</th></tr></thead>
              <tbody>
                {([['instrument', 'Measured by'], ['target', 'Load sent to'], ['loadModel', 'Load'], ['windowS', 'Window (s)'], ['profile', 'Measures'], ['mix', 'Request mix']] as const).map(([k, label]) => (
                  <tr key={k} className={fa[k] !== fb[k] ? 'differs' : ''}>
                    <td className="muted">{label}</td><td><code className="tiny">{String(fa[k] ?? '—')}</code></td><td><code className="tiny">{String(fb[k] ?? '—')}</code></td>
                  </tr>
                ))}
              </tbody>
            </table>
            <p className="muted tiny" style={{ marginBottom: 0 }}>
              The service's own configuration (image, JVM flags, database) is not in the manifest: record it in the plan title or manifest name so each side is clear.
            </p>
          </div>
        </>
      )}
    </div>
    </>
  )
}
