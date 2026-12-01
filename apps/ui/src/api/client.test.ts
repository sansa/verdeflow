import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { api, ApiError } from './client'

function jsonResponse(status: number, body: unknown): Response {
  return new Response(JSON.stringify(body), { status, headers: { 'Content-Type': 'application/json' } })
}

describe('api client', () => {
  beforeEach(() => {
    vi.restoreAllMocks()
  })
  afterEach(() => {
    vi.unstubAllGlobals()
    vi.restoreAllMocks()
  })

  it('fetches a CSRF token and sends it with credentials on a mutation', async () => {
    const fetchMock = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      if (url.endsWith('/api/csrf')) return jsonResponse(200, { csrf_token: 'tok-123' })
      // the mutation
      expect(init?.method).toBe('POST')
      expect((init?.headers as Record<string, string>)['X-CSRF-Token']).toBe('tok-123')
      expect(init?.credentials).toBe('include')
      return jsonResponse(201, { plan: { id: 'p1', title: 'T', created_at: 'now' } })
    })
    vi.stubGlobal('fetch', fetchMock)

    const result = await api.createPlan('proj-1', 'T')
    expect(result.plan.id).toBe('p1')
    expect(fetchMock).toHaveBeenCalledWith(expect.stringContaining('/api/csrf'), expect.anything())
  })

  it('does not request CSRF for a GET', async () => {
    const fetchMock = vi.fn(async (input: RequestInfo | URL) => {
      expect(String(input)).not.toContain('/api/csrf')
      return jsonResponse(200, { projects: [] })
    })
    vi.stubGlobal('fetch', fetchMock)
    await api.projects()
    expect(fetchMock).toHaveBeenCalledTimes(1)
  })

  it('throws an ApiError flagged unauthorized on a 401', async () => {
    vi.stubGlobal('fetch', vi.fn(async () => jsonResponse(401, { error: 'unauthorized' })))
    let caught: unknown
    try {
      await api.projects()
    } catch (e) {
      caught = e
    }
    expect(caught).toBeInstanceOf(ApiError)
    expect((caught as ApiError).unauthorized).toBe(true)
  })

  it('downloads a manifest export with the server filename and credentials', async () => {
    const fetchMock = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      expect(String(input)).toContain('/api/projects/proj-1/manifests/7/export')
      expect(init?.credentials).toBe('include')
      return new Response('PK', {
        status: 200,
        headers: { 'Content-Type': 'application/zip', 'Content-Disposition': 'attachment; filename="verdeflow-plan-manifest-7.zip"' },
      })
    })
    vi.stubGlobal('fetch', fetchMock)
    const { blob, filename } = await api.manifestExport('proj-1', 7)
    expect(filename).toBe('verdeflow-plan-manifest-7.zip')
    expect(blob.size).toBe(2)
  })

  it('raises an ApiError instead of returning an error body as the export', async () => {
    vi.stubGlobal('fetch', vi.fn(async () => jsonResponse(404, { error: 'not_found' })))
    await expect(api.manifestExport('proj-1', 7)).rejects.toBeInstanceOf(ApiError)
  })
})
