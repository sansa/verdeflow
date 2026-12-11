// Typed client for the control-plane API. Browser auth is an encrypted session
// cookie plus CSRF: GET /api/csrf for a token, send it as X-CSRF-Token on
// mutations, and include credentials so the cookie flows. No token is stored in
// JS. A 401 means the session expired or is absent.
import type {
  AccountSession, AdminUser, AgentEvent, ContainerImage, Deployment, RegistryCredential, Artifact, Attempt, CoordinationSummary, DeviceHost, DeviceToken, InstrumentConnection, Invitation, InvitationEmail, InvitationPreview, MailSettingsState, Manifest, Membership, Pagination, PersonalToken, Plan, Project, ProjectRole, Result, Run, RunSummary, RunsPage, RunsQuery, Series, SessionUser, TokenScope, SeriesQueue } from './types'

const BASE = import.meta.env.VITE_API_BASE ?? '/api'

export class ApiError extends Error {
  status: number
  body: unknown

  constructor(status: number, body: unknown) {
    const message = (body as { error?: string } | null)?.error ?? `HTTP ${status}`
    super(message)
    this.name = 'ApiError'
    this.status = status
    this.body = body
  }

  get unauthorized() {
    return this.status === 401
  }
}

let cachedCsrf: string | null = null

async function csrfToken(): Promise<string> {
  if (cachedCsrf) return cachedCsrf
  const res = await fetch(`${BASE}/csrf`, { credentials: 'include' })
  if (!res.ok) throw new ApiError(res.status, await safeJson(res))
  const data = (await res.json()) as { csrf_token: string }
  cachedCsrf = data.csrf_token
  return cachedCsrf
}

async function safeJson(res: Response): Promise<unknown> {
  const text = await res.text()
  return text ? JSON.parse(text) : null
}

async function request<T>(method: string, path: string, body?: unknown): Promise<T> {
  const headers: Record<string, string> = { 'Content-Type': 'application/json' }
  if (method !== 'GET') headers['X-CSRF-Token'] = await csrfToken()
  const res = await fetch(`${BASE}${path}`, {
    method,
    credentials: 'include',
    headers,
    body: body === undefined ? undefined : JSON.stringify(body),
  })
  const data = await safeJson(res)
  if (!res.ok) throw new ApiError(res.status, data)
  return data as T
}

/** "?a=1&b=x" from defined, non-empty values. */
function queryString(query: object): string {
  const params = new URLSearchParams()
  for (const [k, v] of Object.entries(query)) {
    if (v !== undefined && v !== null && v !== '') params.set(k, String(v))
  }
  const q = params.toString()
  return q ? `?${q}` : ''
}

/** A file download from the API, with its server-given name; errors are thrown, not saved. */
async function fetchFile(path: string, fallbackName: string): Promise<{ blob: Blob; filename: string }> {
  const res = await fetch(`${BASE}${path}`, { credentials: 'include' })
  if (!res.ok) throw new ApiError(res.status, await safeJson(res).catch(() => null))
  const disposition = res.headers.get('Content-Disposition') ?? ''
  const filename = /filename="?([^";]+)"?/.exec(disposition)?.[1] ?? fallbackName
  return { blob: await res.blob(), filename }
}

/** Saves a downloaded file in the browser. */
export function saveFile({ blob, filename }: { blob: Blob; filename: string }) {
  const url = URL.createObjectURL(blob)
  const link = document.createElement('a')
  link.href = url
  link.download = filename
  document.body.appendChild(link)
  link.click()
  link.remove()
  setTimeout(() => URL.revokeObjectURL(url), 1000)
}

export const api = {
  async login(email: string, password: string): Promise<void> {
    const token = await csrfToken()
    const res = await fetch(`${BASE}/session`, {
      method: 'POST',
      credentials: 'include',
      headers: { 'Content-Type': 'application/json', 'X-CSRF-Token': token },
      body: JSON.stringify({ email_address: email, password }),
    })
    if (!res.ok) throw new ApiError(res.status, await safeJson(res))
  },

  logout: () => request<unknown>('DELETE', '/session'),
  session: () => request<{ user: SessionUser }>('GET', '/session'),

  projects: () => request<{ projects: Project[] }>('GET', '/projects'),
  project: (id: string) => request<{ project: Project }>('GET', `/projects/${id}`),
  createProject: (name: string) => request<{ project: Project }>('POST', '/projects', { name }),

  // Project members (project maintainer / system admin, browser session).
  memberships: (pid: string) =>
    request<{ memberships: Membership[]; roles: ProjectRole[] }>('GET', `/projects/${pid}/memberships`),
  addMember: (pid: string, email: string, role: ProjectRole) =>
    request<{ membership: Membership }>('POST', `/projects/${pid}/memberships`, { email_address: email, role }),
  updateMember: (pid: string, id: number, role: ProjectRole) =>
    request<{ membership: Membership }>('PATCH', `/projects/${pid}/memberships/${id}`, { role }),
  removeMember: (pid: string, id: number) => request<unknown>('DELETE', `/projects/${pid}/memberships/${id}`),

  // Invitations for people without an account. The invite URL is returned once.
  invitations: (pid: string) => request<{ invitations: Invitation[] }>('GET', `/projects/${pid}/invitations`),
  invite: (pid: string, email: string, role: ProjectRole) =>
    request<{ invitation: Invitation; invite_url: string; email: InvitationEmail }>(
      'POST', `/projects/${pid}/invitations`, { email_address: email, role }),
  revokeInvitation: (pid: string, id: string) => request<unknown>('DELETE', `/projects/${pid}/invitations/${id}`),
  // The invitee's side; the secret travels in the body, never the URL.
  lookupInvitation: (token: string) =>
    request<{ invitation: InvitationPreview }>('POST', '/invitation/lookup', { token }),
  acceptInvitation: (token: string, password: string, passwordConfirmation: string) =>
    request<{ user: { id: number; email_address: string }; project: { id: string; name: string } }>(
      'POST', '/invitation/accept', { token, password, password_confirmation: passwordConfirmation }),

  plans: (pid: string) => request<{ plans: Plan[]; pagination: Pagination }>('GET', `/projects/${pid}/plans`),
  plan: (pid: string, planId: string) => request<{ plan: Plan }>('GET', `/projects/${pid}/plans/${planId}`),
  createPlan: (pid: string, title: string) => request<{ plan: Plan }>('POST', `/projects/${pid}/plans`, { title }),

  createManifest: (pid: string, planId: string, schemaVersion: string, content: unknown) =>
    request<{ manifest: Manifest }>('POST', `/projects/${pid}/manifests`, {
      plan_id: planId, schema_version: schemaVersion, content,
    }),
  manifests: (pid: string) =>
    request<{ manifests: Manifest[]; pagination: Pagination }>('GET', `/projects/${pid}/manifests?per_page=100`),
  manifest: (pid: string, manifestId: number) =>
    request<{ manifest: Manifest }>('GET', `/projects/${pid}/manifests/${manifestId}`),
  acceptManifest: (pid: string, manifestId: number) =>
    request<{ manifest: Manifest }>('POST', `/projects/${pid}/manifests/${manifestId}/accept`),
  // Drafts only: an accepted manifest is immutable.
  updateManifest: (pid: string, manifestId: number, content: unknown) =>
    request<{ manifest: Manifest }>('PATCH', `/projects/${pid}/manifests/${manifestId}`, { content }),
  discardManifest: (pid: string, manifestId: number) =>
    request<{ discarded: boolean }>('DELETE', `/projects/${pid}/manifests/${manifestId}`),

  // The manifest's raw-data ZIP. Fetched (not a plain link) so an error is
  // reported instead of saving an error body as the file.
  manifestExport: (pid: string, manifestId: number) =>
    fetchFile(`/projects/${pid}/manifests/${manifestId}/export`, `manifest-${manifestId}.zip`),
  // VerdeFlow-branded PDF reports.
  // The runs table's filters apply: the report covers the runs the page shows.
  manifestReport: (pid: string, manifestId: number, filters: RunsQuery = {}) =>
    fetchFile(`/projects/${pid}/manifests/${manifestId}/report${queryString(filters)}`, `manifest-${manifestId}.pdf`),
  planReport: (pid: string, planId: string, filters: RunsQuery = {}) =>
    fetchFile(`/projects/${pid}/plans/${planId}/report${queryString(filters)}`, 'plan-report.pdf'),

  series: (pid: string, manifestId: number) =>
    request<{ series: Series[] }>('GET', `/projects/${pid}/manifests/${manifestId}/series`),
  /** Starts a series now, or with queue: true adds it to the series queue (it starts when every other series has ended). */
  startSeries: (pid: string, manifestId: number, queue = false, naming: { name?: string; label?: string } = {}) =>
    request<{ series: Series }>('POST', `/projects/${pid}/manifests/${manifestId}/series`,
      { ...(queue ? { queue: true } : {}), ...(naming.name ? { name: naming.name } : {}), ...(naming.label ? { label: naming.label } : {}) }),
  /** Renames or relabels a series (an empty label removes it). */
  updateSeries: (pid: string, seriesId: string, changes: { name?: string; label?: string }) =>
    request<{ series: Series }>('PATCH', `/projects/${pid}/series/${seriesId}`, changes),
  seriesQueue: (pid: string) => request<SeriesQueue>('GET', `/projects/${pid}/series/queue`),
  cancelSeries: (pid: string, seriesId: string) =>
    request<{ series: Series }>('POST', `/projects/${pid}/series/${seriesId}/cancel`),
  /** One page of a manifest's runs, filtered and sorted on the server. */
  runsPage: (pid: string, manifestId: number, query: RunsQuery = {}) =>
    request<RunsPage>('GET', `/projects/${pid}/manifests/${manifestId}/runs${queryString(query)}`),
  /** One page of a plan's runs across its manifests. */
  planRunsPage: (pid: string, planId: string, query: RunsQuery = {}) =>
    request<RunsPage>('GET', `/projects/${pid}/plans/${planId}/runs${queryString(query)}`),
  /** Every run of a manifest (all pages) matching the filters, for statistics. */
  async runs(pid: string, manifestId: number, filters: RunsQuery = {}): Promise<{ runs: RunSummary[] }> {
    const all: RunSummary[] = []
    for (let page = 1; ; page++) {
      const r = await request<RunsPage>('GET', `/projects/${pid}/manifests/${manifestId}/runs${queryString({ ...filters, page, per_page: 100, sort: 'repetition', dir: 'asc' })}`)
      all.push(...r.runs)
      if (page >= (r.pagination.total_pages ?? 1)) return { runs: all }
    }
  },
  startRun: (pid: string, manifestId: number) =>
    request<{ run: Run; attempt: Attempt }>('POST', `/projects/${pid}/manifests/${manifestId}/runs`),
  run: (pid: string, runId: string) => request<{ run: Run }>('GET', `/projects/${pid}/runs/${runId}`),
  executeRun: (pid: string, runId: string) =>
    request<{ run: Run; status: string }>('POST', `/projects/${pid}/runs/${runId}/execute`),

  results: (pid: string, runId: string) =>
    request<{ results: Result[]; pagination: Pagination }>('GET', `/projects/${pid}/runs/${runId}/results`),
  artifacts: (pid: string, runId: string) =>
    request<{ artifacts: Artifact[]; pagination: Pagination }>('GET', `/projects/${pid}/runs/${runId}/artifacts`),
  coordination: (pid: string, runId: string) =>
    request<{ attempts: CoordinationSummary[] }>('GET', `/projects/${pid}/runs/${runId}/coordination`),
  agentEvents: (pid: string, runId: string) =>
    request<{ events: AgentEvent[] }>('GET', `/projects/${pid}/runs/${runId}/agent_events`),

  // Forgot / reset password (no session needed; the token travels in the body).
  requestPasswordReset: (email: string) => request<unknown>('POST', '/password_resets', { email_address: email }),
  completePasswordReset: (token: string, password: string, passwordConfirmation: string) =>
    request<unknown>('POST', '/password_reset/complete', { token, password, password_confirmation: passwordConfirmation }),

  // The signed-in user's own account.
  accountSessions: () => request<{ sessions: AccountSession[] }>('GET', '/account/sessions'),
  endSession: (id: number) => request<unknown>('DELETE', `/account/sessions/${id}`),
  changePassword: (current: string, password: string, passwordConfirmation: string) =>
    request<unknown>('PATCH', '/account/password', { current_password: current, password, password_confirmation: passwordConfirmation }),

  // Personal access tokens are project-bound; the secret is returned once.
  tokens: (pid: string) => request<{ tokens: PersonalToken[] }>('GET', `/projects/${pid}/personal_access_tokens`),
  createToken: (pid: string, name: string, scopes: TokenScope[], expiresAt: string) =>
    request<{ token: PersonalToken; secret: string }>('POST', `/projects/${pid}/personal_access_tokens`,
      { name, scopes, expires_at: expiresAt }),
  revokeToken: (pid: string, id: string) => request<unknown>('DELETE', `/projects/${pid}/personal_access_tokens/${id}`),

  // Installation administration (system admins, browser session).
  adminUsers: () => request<{ users: AdminUser[] }>('GET', '/admin/users'),
  updateAdminUser: (id: number, changes: Partial<{ lab_operator: boolean; system_admin: boolean; disabled: boolean }>) =>
    request<{ user: AdminUser }>('PATCH', `/admin/users/${id}`, changes),

  // Outgoing mail settings (system admins). The SMTP password is write-only.
  mailSettings: () => request<MailSettingsState>('GET', '/admin/mail_settings'),
  saveMailSettings: (settings: Record<string, unknown>) => request<MailSettingsState>('PATCH', '/admin/mail_settings', settings),
  removeMailSettings: () => request<MailSettingsState>('DELETE', '/admin/mail_settings'),
  sendTestEmail: (to: string) =>
    request<{ status: 'sent' | 'failed' | 'unconfirmed' | 'not_configured'; source: string; error?: string }>(
      'POST', '/admin/mail_settings/test', { to }),

  // Container images and registry logins (#65).
  registryCredentials: (pid: string) =>
    request<{ credentials: RegistryCredential[]; can_manage: boolean }>('GET', `/projects/${pid}/registry_credentials`),
  createRegistryCredential: (pid: string, body: { name: string; registry: string; username: string; token: string }) =>
    request<{ credential: RegistryCredential }>('POST', `/projects/${pid}/registry_credentials`, body),
  updateRegistryCredential: (pid: string, id: string, body: { name?: string; username?: string; token?: string }) =>
    request<{ credential: RegistryCredential }>('PATCH', `/projects/${pid}/registry_credentials/${id}`, body),
  deleteRegistryCredential: (pid: string, id: string) => request<unknown>('DELETE', `/projects/${pid}/registry_credentials/${id}`),
  images: (pid: string) => request<{ images: ContainerImage[] }>('GET', `/projects/${pid}/images`),
  createImage: (pid: string, body: { name: string; repository: string; description?: string; registry_credential_id?: string | null }) =>
    request<{ image: ContainerImage }>('POST', `/projects/${pid}/images`, body),
  deleteImage: (pid: string, id: string) => request<unknown>('DELETE', `/projects/${pid}/images/${id}`),
  imageTags: (pid: string, id: string) => request<{ tags: string[] }>('GET', `/projects/${pid}/images/${id}/tags`),
  resolveImage: (pid: string, id: string, tag: string) =>
    request<{ repository: string; tag: string; digest: string; reference: string }>('GET', `/projects/${pid}/images/${id}/resolve?tag=${encodeURIComponent(tag)}`),
  deployments: (pid: string, manifestId: number) => request<{ deployments: Deployment[] }>('GET', `/projects/${pid}/manifests/${manifestId}/deployments`),
  deploy: (pid: string, manifestId: number) => request<{ deployment: Deployment }>('POST', `/projects/${pid}/manifests/${manifestId}/deployments`),

  // Lab-global instrument registry.
  devices: () => request<{ hosts: DeviceHost[]; can_manage: boolean }>('GET', '/registry/devices'),
  createHost: (slug: string, role: string, issueToken = false) =>
    request<{ host: { resource_id: string; slug: string; role: string; state: string }; secret?: string; token?: DeviceToken }>(
      'POST', '/registry/hosts', { slug, role, issue_token: issueToken }),
  deviceHost: (slug: string) => request<{ host: DeviceHost; can_manage: boolean }>('GET', `/registry/hosts/${slug}`),
  decommissionHost: (slug: string) => request<{ host: { resource_id: string; state: string } }>('POST', `/registry/hosts/${slug}/decommission`),
  createInstrument: (hostResourceId: string, slug: string, model: string, serial?: string, driver?: string,
    connection?: InstrumentConnection) =>
    request<unknown>('POST', '/registry/instruments', { host_resource_id: hostResourceId, slug, model, serial, driver, connection }),
  createChannel: (instrumentResourceId: string, slug: string, capability: unknown) =>
    request<unknown>('POST', '/registry/channels', { instrument_resource_id: instrumentResourceId, slug, capability }),
  transitionChannel: (resourceId: string, state: string) =>
    request<unknown>('POST', '/registry/channels/transition', { resource_id: resourceId, state }),
  // Device agents (vf-agent --daemon): tokens, inventory refresh, detected sources.
  createDeviceToken: (hostSlug: string, name: string) =>
    request<{ token: DeviceToken; secret: string; machine_identity: string }>('POST', `/registry/hosts/${hostSlug}/tokens`, { name }),
  revokeDeviceToken: (hostSlug: string, tokenId: string) =>
    request<unknown>('DELETE', `/registry/hosts/${hostSlug}/tokens/${tokenId}`),
  refreshDevice: (hostSlug: string) =>
    request<{ requested_at: string; agent_online: boolean }>('POST', `/registry/hosts/${hostSlug}/refresh`),
  commissionSource: (hostSlug: string, kind: string) =>
    request<{ channel: { resource_id: string; state: string; instrument: string } }>('POST', `/registry/hosts/${hostSlug}/sources/${kind}`),
}

export type Api = typeof api
