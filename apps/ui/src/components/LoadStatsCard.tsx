import type { LoadStats } from '../stats'

const ms = (v: number | null) => (v === null ? '—' : `${v.toFixed(1)} ms`)
const w = (v: number | null) => (v === null ? '—' : `${v.toFixed(2)} W`)

/**
 * Load-test results over a manifest's runs (#26): what the load generator
 * applied, how the service responded, power by condition, and net energy per
 * request against the idle baselines, with a per-request breakdown.
 */
export function LoadStatsCard({ stats }: { stats: LoadStats }) {
  return (
    <div className="card">
      <div className="section-title">Load test</div>
      <div className="metric-grid">
        <div className="metric">
          <div className="key">Throughput</div>
          <div className="val">{stats.meanRps === null ? '—' : stats.meanRps.toFixed(0)}</div>
          <div className="sub">req/s, mean of {stats.loadRuns} valid loaded run{stats.loadRuns === 1 ? '' : 's'}</div>
        </div>
        <div className="metric">
          <div className="key">Latency p50</div>
          <div className="val">{ms(stats.p50)}</div>
          <div className="sub">p95 {ms(stats.p95)} · p99 {ms(stats.p99)}</div>
        </div>
        <div className="metric">
          <div className="key">Errors</div>
          <div className="val">{stats.errorRatePct === null ? '—' : `${stats.errorRatePct.toFixed(2)}%`}</div>
          <div className="sub">{stats.errors.toLocaleString()} of {stats.requests.toLocaleString()} requests</div>
        </div>
        <div className="metric">
          <div className="key">Power</div>
          <div className="val">{w(stats.loadedPowerW)}</div>
          <div className="sub">loaded · idle baseline {w(stats.baselinePowerW)}</div>
        </div>
        <div className="metric" title="Each loaded run against its own idle baseline: (loaded − baseline power) × window ÷ requests">
          <div className="key">Net energy / request</div>
          <div className="val green">{stats.netMjPerRequest === null ? '—' : `${stats.netMjPerRequest.toFixed(2)} mJ`}</div>
          <div className="sub">
            {stats.pairs === 0 ? 'needs valid loaded + baseline pairs'
              : `${stats.netMjPerRequestSd === null ? '' : `± ${stats.netMjPerRequestSd.toFixed(2)} · `}${stats.pairs} pair${stats.pairs === 1 ? '' : 's'}`}
          </div>
        </div>
        <div className="metric">
          <div className="key">Net power</div>
          <div className="val">{w(stats.netPowerW)}</div>
          <div className="sub">attributable to the load</div>
        </div>
      </div>
      {stats.perRequest.length > 0 && (
        <table className="table" style={{ marginTop: 12 }}>
          <thead>
            <tr><th>Request</th><th>Method</th><th>Path</th><th style={{ textAlign: 'right' }}>Requests</th>
              <th style={{ textAlign: 'right' }}>Errors</th><th style={{ textAlign: 'right' }}>p50</th><th style={{ textAlign: 'right' }}>p95</th></tr>
          </thead>
          <tbody>
            {stats.perRequest.map((r) => (
              <tr key={`${r.method} ${r.path} ${r.name}`}>
                <td>{r.name}</td>
                <td><span className="pill">{r.method}</span></td>
                <td><code className="muted tiny">{r.path}</code></td>
                <td style={{ textAlign: 'right' }}>{r.requests.toLocaleString()}</td>
                <td style={{ textAlign: 'right' }} className={r.errors > 0 ? '' : 'muted'}>{r.errors.toLocaleString()}</td>
                <td style={{ textAlign: 'right' }}>{ms(r.p50)}</td>
                <td style={{ textAlign: 'right' }}>{ms(r.p95)}</td>
              </tr>
            ))}
          </tbody>
        </table>
      )}
      <p className="muted tiny" style={{ marginTop: 10, marginBottom: 0 }}>
        Valid runs only. Latency percentiles are averaged per run. Power covers the measured boundary (e.g. the whole CPU package),
        so the baseline subtraction removes idle draw but not unrelated activity during a run.
      </p>
    </div>
  )
}
