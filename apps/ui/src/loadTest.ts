// The load-test form's model (#26): a draft the user edits field by field,
// converted to and from the manifest's http_load 1.1.0 workload. The manifest
// stays the source of truth; this is only a friendlier way to write it.

export type HttpMethod = 'GET' | 'POST' | 'PUT' | 'PATCH' | 'DELETE'
export const HTTP_METHODS: HttpMethod[] = ['GET', 'POST', 'PUT', 'PATCH', 'DELETE']
export const BODY_METHODS: HttpMethod[] = ['POST', 'PUT', 'PATCH']

export interface HeaderDraft { key: string; name: string; value: string }

export interface RequestDraft {
  key: string // local identity for React lists
  name: string
  method: HttpMethod
  path: string // relative to the target URL
  weight: number
  bodyText: string // JSON text; '' = no body
  headers: HeaderDraft[]
}

export interface LoadTestDraft {
  targetUrl: string
  // 'closed': each worker sends when the previous answers (the service sets the
  // pace); 'fixed': rateRps requests per second in total (open loop).
  loadModel: 'closed' | 'fixed'
  rateRps: number
  // 'mix': each loaded run sends the whole mix; 'per_request': each request
  // runs on its own, so energy per request is measured per request type.
  profile: 'mix' | 'per_request'
  concurrency: number
  timeoutS: number
  warmupS: number
  windowS: number
  cooldownS: number
  seriesWarmupS: number // a prime run before the series' first run (0 = none)
  repetitions: number
  baseline: boolean
  randomize: boolean
  seed: number
  channel: string // commissioned channel to measure with
  collectorHost: string
  instrumentKind: string
  target: string // registry id of the service under test
  loadGenerator: string // registry id of the load generator host
  requests: RequestDraft[]
}

let counter = 0
export const newKey = () => `k${(counter += 1)}`

export function newRequest(over: Partial<RequestDraft> = {}): RequestDraft {
  return { key: newKey(), name: '', method: 'GET', path: '', weight: 1, bodyText: '', headers: [], ...over }
}

export function defaultDraft(channel?: { channel: string; host: string; kind: string }): LoadTestDraft {
  return {
    targetUrl: 'http://127.0.0.1:9966/petclinic',
    loadModel: 'fixed', rateRps: 500, profile: 'mix',
    concurrency: 8, timeoutS: 10, warmupS: 30, windowS: 60, cooldownS: 5,
    // 60 s did not fully warm heavier services (TeaStore, Shopizer): their first repetition still ran high.
    seriesWarmupS: 120,
    repetitions: 3, baseline: true, randomize: true, seed: 42,
    channel: channel?.channel ?? '', collectorHost: channel?.host ?? '', instrumentKind: channel?.kind ?? 'rapl',
    target: 'reg:host/service-under-test', loadGenerator: 'reg:host/loadgen-local',
    requests: [
      newRequest({ name: 'get owner', path: 'api/owners/1', weight: 4 }),
      newRequest({ name: 'list vets', path: 'api/vets', weight: 2 }),
      newRequest({
        name: 'add owner', method: 'POST', path: 'api/owners', weight: 1,
        bodyText: JSON.stringify({ firstName: 'Load', lastName: 'Tester', address: '1 Main St', city: 'Lappeenranta', telephone: '0401234567' }, null, 2),
      }),
    ],
  }
}

/** Field errors, keyed like "targetUrl", "requests.<key>.path", "requests.<key>.body". */
export function validateDraft(d: LoadTestDraft): Record<string, string> {
  const errors: Record<string, string> = {}
  if (!/^http:\/\/[^/\s]+(\/[^\s]*)?$/.test(d.targetUrl)) errors.targetUrl = 'Must be a plain http:// URL (the agent has no TLS client)'
  if (!(d.concurrency >= 1 && d.concurrency <= 256)) errors.concurrency = '1–256'
  if (d.loadModel === 'fixed' && !(d.rateRps > 0 && d.rateRps <= 100000)) errors.rateRps = 'Greater than 0, at most 100000'
  if (!(d.windowS > 0)) errors.windowS = 'Must be greater than 0'
  if (!(d.warmupS >= 0)) errors.warmupS = 'Must be 0 or more'
  if (!(d.seriesWarmupS >= 0 && d.seriesWarmupS <= 3600)) errors.seriesWarmupS = '0–3600'
  if (!(d.repetitions >= 1 && d.repetitions <= 50)) errors.repetitions = '1–50'
  if (!d.channel) errors.channel = 'Pick a commissioned channel (Devices page)'
  if (!d.target.trim()) errors.target = 'Required'
  if (!d.loadGenerator.trim()) errors.loadGenerator = 'Required'
  if (d.requests.length === 0) errors.requests = 'Add at least one request'
  for (const r of d.requests) {
    if (/\s/.test(r.path)) errors[`requests.${r.key}.path`] = 'No spaces (URL-encode them as %20)'
    if (!(r.weight >= 1 && r.weight <= 100)) errors[`requests.${r.key}.weight`] = '1–100'
    if (r.bodyText.trim()) {
      try { JSON.parse(r.bodyText) } catch (e) { errors[`requests.${r.key}.body`] = `Not valid JSON: ${(e as Error).message}` }
    }
    r.headers.forEach((h) => {
      if (h.name && !/^[A-Za-z0-9-]+$/.test(h.name)) errors[`requests.${r.key}.headers`] = 'Header names: letters, digits, and "-" only'
    })
  }
  return errors
}

/** The manifest document for a draft (call when validateDraft is empty). */
export function draftToManifest(d: LoadTestDraft): Record<string, unknown> {
  const instrumentConfig = d.instrumentKind === 'rapl' ? { zone_path: '/sys/class/powercap/intel-rapl:0' } : {}
  return {
    schema_version: '0.1.0',
    repetitions: d.repetitions,
    ordering: { randomize: d.randomize, seed: d.seed },
    method: {
      warmup_s: d.warmupS, measurement_window_s: d.windowS, cooldown_s: d.cooldownS, baseline: d.baseline ? 'idle' : 'none',
      profile: d.profile,
      ...(d.seriesWarmupS > 0 ? { series_warmup_s: d.seriesWarmupS } : {}),
    },
    workload: {
      kind: 'http_load', schema_version: '1.2.0',
      config: {
        target_url: d.targetUrl.replace(/\/+$/, ''), concurrency: d.concurrency, timeout_s: d.timeoutS,
        ...(d.loadModel === 'fixed' ? { rate_rps: d.rateRps } : {}),
        requests: d.requests.map((r) => {
          const headers = Object.fromEntries(r.headers.filter((h) => h.name.trim()).map((h) => [h.name.trim(), h.value]))
          return {
            ...(r.name.trim() ? { name: r.name.trim() } : {}),
            method: r.method,
            path: r.path.trim().replace(/^\/+/, ''),
            weight: r.weight,
            ...(Object.keys(headers).length ? { headers } : {}),
            ...(r.bodyText.trim() ? { body: JSON.parse(r.bodyText) } : {}),
          }
        }),
      },
    },
    measurement: {
      instruments: [{ kind: d.instrumentKind, schema_version: d.instrumentKind === 'rapl' ? '1.1.0' : '1.0.0', resource_id: d.channel, config: instrumentConfig }],
    },
    resources: { collector_host: d.collectorHost, target: d.target, load_generator: d.loadGenerator },
  }
}

type Json = Record<string, unknown>

/** A draft from an existing manifest with an http_load 1.1.0+ workload, or null. */
export function manifestToDraft(content: unknown): LoadTestDraft | null {
  const c = content as Json | null
  const workload = c?.workload as Json | undefined
  if (!workload || workload.kind !== 'http_load' || !['1.1.0', '1.2.0'].includes(String(workload.schema_version))) return null
  const config = (workload.config ?? {}) as Json
  const method = (c?.method ?? {}) as Json
  const ordering = (c?.ordering ?? {}) as Json
  const resources = (c?.resources ?? {}) as Json
  const instrument = (((c?.measurement as Json | undefined)?.instruments as Json[] | undefined) ?? [])[0] ?? {}
  const num = (v: unknown, fallback: number) => (typeof v === 'number' ? v : fallback)
  return {
    targetUrl: String(config.target_url ?? ''),
    loadModel: typeof config.rate_rps === 'number' ? 'fixed' : 'closed',
    rateRps: num(config.rate_rps, 500),
    profile: method.profile === 'per_request' ? 'per_request' : 'mix',
    concurrency: num(config.concurrency, 8),
    timeoutS: num(config.timeout_s, 10),
    warmupS: num(method.warmup_s, 0),
    windowS: num(method.measurement_window_s, 60),
    cooldownS: num(method.cooldown_s, 0),
    seriesWarmupS: num(method.series_warmup_s, 0),
    repetitions: num(c?.repetitions, 1),
    baseline: method.baseline === 'idle',
    randomize: ordering.randomize === true,
    seed: num(ordering.seed, 42),
    channel: String(instrument.resource_id ?? ''),
    collectorHost: String(resources.collector_host ?? ''),
    instrumentKind: String(instrument.kind ?? 'rapl'),
    target: String(resources.target ?? ''),
    loadGenerator: String(resources.load_generator ?? ''),
    requests: ((config.requests as Json[] | undefined) ?? []).map((r) => newRequest({
      name: String(r.name ?? ''),
      method: (HTTP_METHODS.includes(r.method as HttpMethod) ? r.method : 'GET') as HttpMethod,
      path: String(r.path ?? ''),
      weight: num(r.weight, 1),
      bodyText: r.body === undefined ? '' : JSON.stringify(r.body, null, 2),
      headers: Object.entries((r.headers ?? {}) as Record<string, string>).map(([name, value]) => ({ key: newKey(), name, value })),
    })),
  }
}
