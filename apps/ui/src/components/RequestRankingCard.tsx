import { useRef, useState } from 'react'
import { downloadPng, downloadSvg, fileBase, rankingSvg, type FigureRow } from '../rankingExport'
import { median, outlierIndices, welch, type RequestEnergy } from '../stats'

type ViewKey = 'energy' | 'p95' | 'p50' | 'p99' | 'rps' | 'errors' | 'late'

interface View {
  key: ViewKey
  label: string
  /** The column header for the ranked value. */
  heading: string
  /** Higher is worse (cost) or better (throughput): the heat scale follows it. */
  worse: 'higher' | 'lower'
  value: (r: RequestEnergy) => number | null
  /** Per-run values, for telling requests apart (Welch's t-test). */
  runs: (r: RequestEnergy) => number[]
  format: (v: number) => string
  detail?: (r: RequestEnergy) => string
  hint: string
}

/** Labels for the secondary facts in an exported figure (kept short to fit). */
const SHORT_LABEL: Record<ViewKey, string> = { energy: 'energy ', p95: 'p95 ', p50: 'p50 ', p99: 'p99 ', rps: '', errors: 'errors ', late: 'late ' }

const pct = (part: number, whole: number) => (whole > 0 ? (part / whole) * 100 : null)

const VIEWS: View[] = [
  {
    key: 'energy', label: 'Energy / request', heading: 'Net energy / request', worse: 'higher',
    value: (r) => r.energy.mean, runs: (r) => r.values, format: (v) => `${v.toFixed(2)} mJ`,
    detail: (r) => (r.energy.n === 0 ? 'no valid pair yet' : r.energy.ci95 !== null ? `± ${r.energy.ci95.toFixed(2)} (95% CI) · n=${r.energy.n}` : `n=${r.energy.n} (needs 2 for a CI)`),
    hint: 'Measured net energy of one request: (loaded − idle-baseline power) × window ÷ requests. Optimize from the top.',
  },
  {
    key: 'p95', label: 'Latency p95', heading: 'Latency p95', worse: 'higher',
    value: (r) => r.p95, runs: (r) => r.perRun.p95, format: (v) => `${v.toFixed(1)} ms`, detail: (r) => (r.p50 !== null ? `p50 ${r.p50.toFixed(1)} ms` : ''),
    hint: '95th-percentile latency at the same load: the slow tail users notice. At a fixed rate it counts from the scheduled send time.',
  },
  {
    key: 'p50', label: 'Latency p50', heading: 'Latency p50', worse: 'higher',
    value: (r) => r.p50, runs: (r) => r.perRun.p50, format: (v) => `${v.toFixed(1)} ms`, detail: (r) => (r.p95 !== null ? `p95 ${r.p95.toFixed(1)} ms` : ''),
    hint: 'Median latency at the same load.',
  },
  {
    key: 'p99', label: 'Latency p99', heading: 'Latency p99', worse: 'higher',
    value: (r) => r.p99, runs: (r) => r.perRun.p99, format: (v) => `${v.toFixed(1)} ms`, detail: (r) => (r.p95 !== null ? `p95 ${r.p95.toFixed(1)} ms` : ''),
    hint: '99th-percentile latency: the worst 1% of requests.',
  },
  {
    key: 'rps', label: 'Throughput', heading: 'Throughput', worse: 'lower',
    value: (r) => r.rps, runs: (r) => r.perRun.rps, format: (v) => `${v.toFixed(0)} req/s`,
    hint: 'Achieved requests per second. At a fixed rate every request should reach the target; one that falls short could not keep up.',
  },
  {
    key: 'errors', label: 'Error rate', heading: 'Error rate', worse: 'higher',
    value: (r) => pct(r.errors, r.requests), runs: (r) => r.perRun.errorPct, format: (v) => `${v.toFixed(2)}%`, detail: (r) => `${r.errors.toLocaleString()} of ${r.requests.toLocaleString()}`,
    hint: 'Non-2xx responses and transport errors, as a share of requests sent.',
  },
  {
    key: 'late', label: 'Late requests', heading: 'Sent late', worse: 'higher',
    value: (r) => pct(r.late, r.requests), runs: (r) => r.perRun.latePct, format: (v) => `${v.toFixed(2)}%`, detail: (r) => `${r.late.toLocaleString()} of ${r.requests.toLocaleString()}`,
    hint: 'Fixed rate only: requests sent more than 10 ms behind schedule, because the service or the in-flight limit could not keep up.',
  },
]

/**
 * Whether `a` is clearly worse than `b` in this view: the 95% CI of the
 * difference (Welch) excludes zero in the bad direction. False when either
 * side has fewer than two runs.
 */
function clearlyWorse(view: View, a: RequestEnergy, b: RequestEnergy): boolean {
  const d = welch(view.runs(b), view.runs(a)) // a − b
  if (!d) return false
  return view.worse === 'higher' ? d.lo > 0 : d.hi < 0
}

/**
 * The other statistic (median under the mean, mean under the median) and any
 * outlier runs, flagged robustly (> 3 MAD-scaled SDs from the median).
 */
function Spread({ view, r, stat }: { view: View; r: RequestEnergy; stat: 'mean' | 'median' }) {
  const runs = view.runs(r)
  const m = median(runs)
  const outliers = outlierIndices(runs).map((i) => runs[i])
  const mean = view.value(r)
  const other = stat === 'mean' ? (m !== null ? `median ${view.format(m)}` : '') : (mean !== null ? `mean ${view.format(mean)}` : '')
  return (
    <div className="muted tiny">
      {other}
      {outliers.length > 0 && (
        <span className="pill warning outlier-pill"
          title={`Outlier run${outliers.length > 1 ? 's' : ''}: ${outliers.map((x) => view.format(x)).join(', ')} (more than 3 robust SDs from the median of ${runs.length} runs)`}>
          {outliers.length} outlier run{outliers.length > 1 ? 's' : ''}
        </span>
      )}
    </div>
  )
}

/** Heat colour for a position from best (0) to worst (1): green → amber → red. */
function heat(t: number): string {
  const clamp = Math.min(1, Math.max(0, t))
  const hue = 130 - clamp * 130 // 130 = green, 45 ≈ amber, 0 = red
  return `hsl(${hue}, 65%, 46%)`
}

/**
 * Request types from a per-request profile (#26), ranked by the chosen view:
 * energy per request, latency percentiles, throughput, errors, or late sends.
 * Each row carries a heat bar from best (green) to worst (red).
 */
export function RequestRankingCard({ rows, context }: {
  rows: RequestEnergy[]
  /** For exported figures: what was measured, e.g. plan · manifest and the instrument. */
  context?: { title: string; subtitle?: string }
}) {
  const [viewKey, setViewKey] = useState<ViewKey>('energy')
  // Mean (with significance badges) or median (robust to a single outlier run).
  const [stat, setStat] = useState<'mean' | 'median'>('mean')
  const view = VIEWS.find((v) => v.key === viewKey)!
  const valueOf = (r: RequestEnergy) => (stat === 'median' ? median(view.runs(r)) ?? view.value(r) : view.value(r))
  const valued = rows.map((r) => ({ r, v: valueOf(r) }))
  const known = valued.filter((x): x is { r: RequestEnergy; v: number } => x.v !== null && Number.isFinite(x.v))
  const values = known.map((x) => x.v)
  const lo = Math.min(...values)
  const hi = Math.max(...values)
  // Worst first: highest cost, or lowest throughput.
  const ranked = [...known].sort((a, b) => (view.worse === 'higher' ? b.v - a.v : a.v - b.v))
    .concat(valued.filter((x) => x.v === null || !Number.isFinite(x.v)) as { r: RequestEnergy; v: number }[])
  const badness = (v: number) => (hi === lo ? 0.5 : view.worse === 'higher' ? (v - lo) / (hi - lo) : (hi - v) / (hi - lo))
  const best = view.worse === 'higher' ? lo : hi
  // Worst / Best only when clearly separated from every other request; with
  // overlapping intervals the ranking by mean is not conclusive.
  const top = ranked[0]?.r
  const bottom = known.length > 1 ? ranked[known.length - 1].r : undefined
  const others = (r: RequestEnergy) => known.map((x) => x.r).filter((o) => o !== r)
  // The significance test compares means, so the badges are shown in the mean view only.
  const worstIsClear = stat === 'mean' && !!top && known.length > 1 && others(top).every((o) => clearlyWorse(view, top, o))
  const bestIsClear = stat === 'mean' && !!bottom && others(bottom).every((o) => clearlyWorse(view, o, bottom))
  // Relative cost follows the selected statistic (mean or median).
  const energyMin = Math.min(...rows.map((r) => valueOf(r)).filter((m): m is number => m !== null && m > 0))

  // The exported image: exactly this view and statistic.
  const figureRows: FigureRow[] = ranked.map(({ r, v }, i) => {
    const has = v !== null && v !== undefined && Number.isFinite(v)
    const ci = viewKey === 'energy' && stat === 'mean' ? r.energy.ci95 : null
    const others = VIEWS.filter((o) => o.key !== viewKey && ['energy', 'p95', 'rps'].includes(o.key))
      .map((o) => { const ov = o.value(r); return ov === null ? null : `${SHORT_LABEL[o.key]}${o.format(ov)}` })
      .filter(Boolean).join(' · ')
    return {
      rank: i + 1, name: r.name, method: r.method, path: r.path, value: has ? v : null,
      valueText: has ? `${view.format(v)}${ci !== null ? ` ± ${ci.toFixed(2)}` : ''}` : '—',
      ciLo: has && ci !== null ? v - ci : null, ciHi: has && ci !== null ? v + ci : null,
      badness: has ? badness(v) : 0, extra: others,
      badge: i === 0 && worstIsClear ? 'Worst' : r === bottom && bestIsClear ? 'Best' : null,
    }
  })
  const runsPerRequest = Math.max(0, ...rows.map((r) => view.runs(r).length))
  const unit = viewKey === 'energy' ? 'mJ per request' : viewKey === 'rps' ? 'requests per second' : ['errors', 'late'].includes(viewKey) ? '% of requests' : 'ms'
  const figure = (credit: boolean) => rankingSvg({
    title: `${view.heading}${context ? ` · ${context.title}` : ''}`,
    subtitle: [context?.subtitle, `${stat === 'mean' ? 'Mean' : 'Median'} of ${runsPerRequest} run${runsPerRequest === 1 ? '' : 's'} per request${viewKey === 'energy' && stat === 'mean' ? ', with 95% CI' : ''}; worst first`]
      .filter(Boolean).join(' · '),
    rows: figureRows, unit,
    caption: `Each request ran on its own at the same load, against an idle baseline. ${view.hint}`,
    credit,
  })
  const name = fileBase(`${context?.title ?? 'request ranking'} ${view.label} ${stat}`)
  const menu = useRef<HTMLDetailsElement>(null)
  const [exportError, setExportError] = useState<string | null>(null)
  const exportAs = async (kind: 'svg' | 'png', credit: boolean) => {
    menu.current?.removeAttribute('open')
    setExportError(null)
    const svg = figure(credit)
    try {
      if (kind === 'svg') downloadSvg(svg, name)
      else await downloadPng(svg, name)
    } catch (e) {
      setExportError(`Could not export: ${(e as Error).message}`)
    }
  }

  return (
    <div className="card">
      <div className="spread" style={{ flexWrap: 'wrap', gap: 10, marginBottom: 8 }}>
        <div className="section-title" style={{ margin: 0 }}>Request ranking</div>
        <div className="row" style={{ gap: 8, flexWrap: 'wrap' }}>
        <details className="download-menu" ref={menu}>
          <summary className="btn sm" title="Download this view as an image (white background)">Download</summary>
          <div className="download-menu-list" role="menu">
            <button type="button" role="menuitem" onClick={() => exportAs('svg', true)}>SVG <span className="muted tiny">vector, scales cleanly</span></button>
            <button type="button" role="menuitem" onClick={() => exportAs('png', true)}>PNG <span className="muted tiny">2× resolution</span></button>
            <button type="button" role="menuitem" onClick={() => exportAs('svg', false)}>SVG without credit <span className="muted tiny">no branding</span></button>
            <button type="button" role="menuitem" onClick={() => exportAs('png', false)}>PNG without credit</button>
          </div>
        </details>
        <div className="segmented" role="group" aria-label="Statistic">
          {(['mean', 'median'] as const).map((k) => (
            <button key={k} type="button" aria-pressed={stat === k} className={stat === k ? 'on' : ''} onClick={() => setStat(k)}
              title={k === 'mean' ? 'Mean over runs, with 95% CI and significance badges' : 'Median over runs: robust to a single outlier run'}>
              {k === 'mean' ? 'Mean' : 'Median'}
            </button>
          ))}
        </div>
        <div className="segmented" role="group" aria-label="Rank requests by">
          {VIEWS.map((v) => (
            <button key={v.key} type="button" aria-pressed={v.key === viewKey} className={v.key === viewKey ? 'on' : ''}
              onClick={() => setViewKey(v.key)} title={v.hint}>
              {v.label}
            </button>
          ))}
        </div>
        </div>
      </div>
      {exportError && <div className="banner">{exportError}</div>}
      <p className="muted tiny" style={{ marginTop: 0 }}>
        Each request ran on its own at the same load, against an idle baseline. Ranked by the <strong>{stat}</strong> {view.heading.toLowerCase()}, worst first. {view.hint}
      </p>
      <table className="table ranking">
        <thead>
          <tr>
            <th style={{ width: 28 }}>#</th><th>Request</th>
            <th style={{ textAlign: 'right' }} className="ranked">{view.heading}</th>
            <th style={{ width: '24%' }}>
              <span className="heat-legend" aria-hidden="true"><span>best</span><i /><span>worst</span></span>
            </th>
            {VIEWS.filter((v) => v.key !== viewKey && ['energy', 'p95', 'rps'].includes(v.key)).map((v) => (
              <th key={v.key} style={{ textAlign: 'right' }}>{v.heading}</th>
            ))}
            {viewKey === 'energy' && <th style={{ textAlign: 'right' }} title="Compared with the cheapest request">Relative</th>}
          </tr>
        </thead>
        <tbody>
          {ranked.map(({ r, v }, i) => {
            const has = v !== null && v !== undefined && Number.isFinite(v)
            const t = has ? badness(v) : 0
            const width = has && hi > 0 ? Math.max(3, (Math.abs(v) / Math.max(Math.abs(hi), Math.abs(lo))) * 100) : 0
            return (
              <tr key={r.index}>
                <td className="muted tiny">{i + 1}</td>
                <td>
                  <div>
                    {r.name}
                    {i === 0 && has && known.length > 1 && stat === 'mean' && (worstIsClear
                      ? <span className="pill danger" style={{ marginLeft: 8 }} title="Clearly worse than every other request (95% CI)">Worst</span>
                      : v !== best && <span className="muted tiny" style={{ marginLeft: 8 }} title="Its interval overlaps another request's: not conclusively the worst">highest mean · overlaps others</span>)}
                    {r === bottom && bestIsClear && <span className="pill success" style={{ marginLeft: 8 }} title="Clearly better than every other request (95% CI)">Best</span>}
                  </div>
                  <div className="muted tiny">{r.method && <span className="pill" style={{ marginRight: 6 }}>{r.method}</span>}<code>{r.path}</code></div>
                </td>
                <td style={{ textAlign: 'right', whiteSpace: 'nowrap' }} className="ranked">
                  <strong>{has ? view.format(v) : '—'}</strong>
                  {view.detail && stat === 'mean' && <div className="muted tiny">{view.detail(r)}</div>}
                  <Spread view={view} r={r} stat={stat} />
                </td>
                <td>
                  <div className="heat-bar" aria-label={has ? `${Math.round(t * 100)}% of the way from best to worst` : 'no value'}>
                    <span style={{ width: `${width}%`, background: has ? heat(t) : 'transparent' }} />
                  </div>
                </td>
                {VIEWS.filter((o) => o.key !== viewKey && ['energy', 'p95', 'rps'].includes(o.key)).map((o) => {
                  const ov = o.value(r)
                  return <td key={o.key} style={{ textAlign: 'right' }} className="muted">{ov === null ? '—' : o.format(ov)}</td>
                })}
                {viewKey === 'energy' && (
                  <td style={{ textAlign: 'right' }}>{has && Number.isFinite(energyMin) ? `×${(v / energyMin).toFixed(1)}` : '—'}</td>
                )}
              </tr>
            )
          })}
        </tbody>
      </table>
      <p className="muted tiny" style={{ marginTop: 10, marginBottom: 0 }}>
        The colour runs from the best request (green) to the worst (red) in this view; the bar length is the value relative to the largest.
        <strong> Worst</strong> and <strong>Best</strong> (mean view) are shown only when that request is clearly separated from every other one
        (the 95% CI of each difference excludes zero); otherwise the order by mean is not conclusive. Runs more than 3 robust standard deviations
        from a request's median are flagged as outliers; the median view ranks without letting them pull the order.
        {viewKey === 'energy' && ' A near-zero or negative energy is within measurement noise; overlapping intervals cannot be told apart.'}
      </p>
    </div>
  )
}
