import { manifestToDraft } from '../loadTest'

/**
 * A manifest's HTTP load test, read back from its http_load workload (#26):
 * what is sent (the request mix with methods, paths, weights, headers, and
 * bodies), how hard and for how long, and how many runs a series makes.
 */
export function WorkloadCard({ content }: { content: unknown }) {
  const d = manifestToDraft(content)
  if (!d) return null
  const total = d.requests.reduce((a, r) => a + r.weight, 0) || 1
  const runs = d.repetitions * ((d.profile === 'per_request' ? d.requests.length : 1) + (d.baseline ? 1 : 0)) + (d.seriesWarmupS > 0 ? 1 : 0)
  return (
    <div className="card">
      <div className="section-title">Workload · HTTP load test</div>
      <div className="workload-facts">
        <span><span className="muted">Service</span> <code>{d.targetUrl}</code></span>
        <span><span className="muted">Load</span> {d.loadModel === 'fixed' ? `fixed ${d.rateRps} req/s, up to ${d.concurrency} in flight` : `closed loop, ${d.concurrency} workers`}</span>
        <span><span className="muted">Measures</span> {d.profile === 'per_request' ? 'each request separately' : 'the whole mix'}</span>
        <span><span className="muted">Warm-up</span> {d.warmupS} s per run{d.seriesWarmupS > 0 ? `, ${d.seriesWarmupS} s before the series` : ''}</span>
        <span><span className="muted">Measured window</span> {d.windowS} s</span>
        <span><span className="muted">Series</span> {runs} runs</span>
        <span><span className="muted">Measured by</span> <code>{d.channel.replace(/^reg:channel\//, '')}</code></span>
      </div>
      <table className="table" style={{ marginTop: 10 }}>
        <thead><tr><th>Request</th><th>Method</th><th>Path</th><th style={{ textAlign: 'right' }}>Weight</th><th style={{ textAlign: 'right' }}>Share</th><th>Headers</th><th>Body</th></tr></thead>
        <tbody>
          {d.requests.map((r) => (
            <tr key={r.key}>
              <td>{r.name || <span className="muted">—</span>}</td>
              <td><span className="pill">{r.method}</span></td>
              <td><code className="muted tiny">{r.path}</code></td>
              <td style={{ textAlign: 'right' }}>{r.weight}</td>
              <td style={{ textAlign: 'right' }}>{((r.weight / total) * 100).toFixed(0)}%</td>
              <td className="muted tiny">{r.headers.length ? r.headers.map((h) => `${h.name}: ${h.value}`).join(', ') : '—'}</td>
              <td>
                {r.bodyText ? (
                  <details>
                    <summary className="muted tiny" style={{ cursor: 'pointer' }}>JSON ({r.bodyText.length} chars)</summary>
                    <pre className="input" style={{ whiteSpace: 'pre-wrap', margin: '6px 0 0', fontSize: 11 }}>{r.bodyText}</pre>
                  </details>
                ) : <span className="muted tiny">—</span>}
              </td>
            </tr>
          ))}
        </tbody>
      </table>
    </div>
  )
}
