import { describe, expect, it } from 'vitest'
import {
  defaultDraft, draftToManifest, manifestToDraft, newDeploy, newRequest, normalizeRepository, validateDraft,
  type DeployDraft, type LoadTestDraft,
} from './loadTest'

const channel = { channel: 'reg:channel/package-0', host: 'reg:host/lab', kind: 'rapl' }

describe('load test draft', () => {
  it('round-trips through the manifest', () => {
    const draft = defaultDraft(channel)
    draft.requests[0].headers = [{ key: 'h', name: 'X-Trace', value: 'abc' }]
    const manifest = draftToManifest(draft) as Record<string, any>
    expect(manifest.workload.kind).toBe('http_load')
    expect(manifest.workload.schema_version).toBe('1.2.0')
    expect(manifest.method).toEqual({ warmup_s: 30, measurement_window_s: 60, cooldown_s: 5, baseline: 'idle', profile: 'mix', series_warmup_s: 120 })
    expect(manifestToDraft(manifest)!.seriesWarmupS).toBe(120)
    const add = manifest.workload.config.requests[2]
    expect(add).toMatchObject({ name: 'add owner', method: 'POST', path: 'api/owners', weight: 1 })
    expect(add.body.firstName).toBe('Load') // parsed JSON, not a string
    expect(manifest.workload.config.requests[0].headers).toEqual({ 'X-Trace': 'abc' })
    expect(manifest.resources).toEqual({ collector_host: 'reg:host/lab', target: 'reg:host/service-under-test', load_generator: 'reg:host/loadgen-local' })

    const back = manifestToDraft(manifest)!
    expect(back.requests.map((r) => [r.method, r.path, r.weight])).toEqual(draft.requests.map((r) => [r.method, r.path, r.weight]))
    expect(JSON.parse(back.requests[2].bodyText)).toEqual(JSON.parse(draft.requests[2].bodyText))
    expect(back.requests[0].headers.map((h) => [h.name, h.value])).toEqual([['X-Trace', 'abc']])
    expect([back.channel, back.baseline, back.repetitions]).toEqual(['reg:channel/package-0', true, 3])
  })

  it('normalizes paths and omits empty names, headers, and bodies', () => {
    const draft = { ...defaultDraft(channel), targetUrl: 'http://h:1/base/', requests: [newRequest({ path: '/api/x', headers: [{ key: 'k', name: '  ', value: 'v' }] })] }
    const req = (draftToManifest(draft) as Record<string, any>).workload.config
    expect(req.target_url).toBe('http://h:1/base')
    expect(req.requests[0]).toEqual({ method: 'GET', path: 'api/x', weight: 1 })
  })

  it('validates fields the way the server will', () => {
    const draft = defaultDraft()
    draft.targetUrl = 'https://secure.test'
    draft.requests[2].bodyText = '{ not json'
    draft.requests[0].path = 'api/a b'
    draft.requests[1].weight = 0
    const errors = validateDraft(draft)
    expect(errors.targetUrl).toMatch(/http:\/\//)
    expect(errors.channel).toBeTruthy()
    expect(errors[`requests.${draft.requests[2].key}.body`]).toMatch(/Not valid JSON/)
    expect(errors[`requests.${draft.requests[0].key}.path`]).toMatch(/No spaces/)
    expect(errors[`requests.${draft.requests[1].key}.weight`]).toBe('1–100')
    expect(validateDraft(defaultDraft(channel))).toEqual({})
  })

  it('writes a fixed rate and a per-request profile, and reads them back', () => {
    const draft = { ...defaultDraft(channel), loadModel: 'fixed' as const, rateRps: 750, profile: 'per_request' as const }
    const m = draftToManifest(draft) as Record<string, any>
    expect(m.workload.schema_version).toBe('1.2.0')
    expect(m.workload.config.rate_rps).toBe(750)
    expect(m.method.profile).toBe('per_request')
    const back = manifestToDraft(m)!
    expect([back.loadModel, back.rateRps, back.profile]).toEqual(['fixed', 750, 'per_request'])
    const closed = draftToManifest({ ...draft, loadModel: 'closed' }) as Record<string, any>
    expect('rate_rps' in closed.workload.config).toBe(false)
    expect(manifestToDraft(closed)!.loadModel).toBe('closed')
    expect(validateDraft({ ...draft, rateRps: 0 }).rateRps).toBeTruthy()
  })

  it('reads only http_load 1.1.0+ manifests', () => {
    expect(manifestToDraft({ measurement: {} })).toBeNull()
    expect(manifestToDraft({ workload: { kind: 'http_load', schema_version: '1.0.0', config: {} } })).toBeNull()
  })
})

describe('deploying the service from a project image (#65)', () => {
  const withDeploy = (over: Partial<DeployDraft> = {}): LoadTestDraft => ({
    ...defaultDraft({ channel: 'reg:channel/pi-pmic', host: 'reg:host/pi-01', kind: 'pi5_pmic' }),
    target: 'reg:host/pi-01',
    deploy: newDeploy({
      repository: 'ghcr.io/sansa/petclinic-rest', tag: 'd0-d3', port: 9966, readinessPath: '/petclinic/actuator/health',
      env: [{ key: 'e1', name: 'SPRING_PROFILES_ACTIVE', value: 'postgres' }],
      dbRepository: 'postgres', dbTag: '16', dbName: 'db', dbEnv: [{ key: 'e2', name: 'POSTGRES_PASSWORD', value: 'petclinic' }],
      dbLatencyMs: 1, ...over,
    }),
  })

  it('writes the target block with the database and its added latency', () => {
    const target = draftToManifest(withDeploy()).target as Record<string, unknown>
    expect(target).toEqual({
      repository: 'ghcr.io/sansa/petclinic-rest', tag: 'd0-d3', ports: [9966],
      env: { SPRING_PROFILES_ACTIVE: 'postgres' },
      readiness: { kind: 'http', port: 9966, path: '/petclinic/actuator/health', timeout_s: 300 },
      dependencies: [{ name: 'db', repository: 'docker.io/library/postgres', tag: '16', env: { POSTGRES_PASSWORD: 'petclinic' }, added_latency_ms: 1 }],
    })
  })

  it('reads a pinned target back into the form', () => {
    const content = draftToManifest(withDeploy())
    ;(content.target as Record<string, unknown>).image_ref = `sha256:${'a'.repeat(64)}`
    const back = manifestToDraft(content)!.deploy!
    expect(back.repository).toBe('ghcr.io/sansa/petclinic-rest')
    expect(back.dbRepository).toBe('docker.io/library/postgres')
    expect(back.dbLatencyMs).toBe(1)
    expect(back.env.map((e) => e.name)).toEqual(['SPRING_PROFILES_ACTIVE'])
  })

  it('waits for the port when there is no readiness path, and leaves out an absent database', () => {
    const target = draftToManifest(withDeploy({ readinessPath: '', dbRepository: '' })).target as Record<string, unknown>
    expect(target.readiness).toEqual({ kind: 'tcp', port: 9966, timeout_s: 300 })
    expect(target.dependencies).toBeUndefined()
  })

  it('checks the deployment fields', () => {
    const errors = validateDraft(withDeploy({ repository: '', readinessPath: 'health', dbLatencyMs: 500, env: [{ key: 'x', name: 'BAD NAME', value: '' }] }))
    expect(errors['deploy.repository']).toBeTruthy()
    expect(errors['deploy.readinessPath']).toBe('Starts with /')
    expect(errors['deploy.dbLatencyMs']).toBe('0–200 ms')
    expect(errors['deploy.env']).toBeTruthy()
    expect(Object.keys(validateDraft(withDeploy())).filter((k) => k.startsWith('deploy'))).toEqual([])
  })

  it('names Docker Hub images in full', () => {
    expect(normalizeRepository('postgres')).toBe('docker.io/library/postgres')
    expect(normalizeRepository('bitnami/mysql')).toBe('docker.io/bitnami/mysql')
    expect(normalizeRepository('ghcr.io/sansa/app')).toBe('ghcr.io/sansa/app')
  })
})
