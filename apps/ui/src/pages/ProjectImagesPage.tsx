import { useCallback, useEffect, useState, type FormEvent } from 'react'
import { useParams } from 'react-router-dom'
import { api, ApiError } from '../api/client'
import type { ContainerImage, RegistryCredential } from '../api/types'
import { Breadcrumb } from '../components/Breadcrumb'
import { useConfirm } from '../components/confirm'
import { Select } from '../components/Select'
import { StatusDot } from '../components/StatusDot'
import { ago } from '../components/deviceAgent'

/**
 * A project's container images (the software under test and its dependencies)
 * and the registry logins that pull them. A plan's load test deploys one of
 * these images on its target machine; the machine's agent gets the login only
 * when it deploys, and never keeps it.
 */
export function ProjectImagesPage() {
  const { projectId = '' } = useParams()
  const confirm = useConfirm()
  const [projectName, setProjectName] = useState('')
  const [credentials, setCredentials] = useState<RegistryCredential[]>([])
  const [images, setImages] = useState<ContainerImage[]>([])
  const [canManage, setCanManage] = useState(false)
  const [error, setError] = useState<string | null>(null)
  const [busy, setBusy] = useState(false)
  const [tags, setTags] = useState<Record<string, string[] | string>>({})

  const load = useCallback(async () => {
    try {
      const [c, i] = await Promise.all([api.registryCredentials(projectId), api.images(projectId)])
      setCredentials(c.credentials)
      setCanManage(c.can_manage)
      setImages(i.images)
    } catch {
      setError('Could not load images.')
    }
  }, [projectId])

  useEffect(() => {
    api.project(projectId).then((r) => setProjectName(r.project.name)).catch(() => {})
    load()
  }, [projectId, load])

  const act = async (fn: () => Promise<unknown>, fallback: string) => {
    setBusy(true); setError(null)
    try { await fn(); await load(); return true } catch (e) {
      const detail = e instanceof ApiError ? ((e.body as { details?: string[]; detail?: string })?.details?.join('; ') ?? (e.body as { detail?: string })?.detail ?? e.message) : ''
      setError(detail ? `${fallback} (${detail})` : fallback)
      return false
    } finally { setBusy(false) }
  }

  async function showTags(image: ContainerImage) {
    setTags((t) => ({ ...t, [image.id]: 'loading…' }))
    try {
      const r = await api.imageTags(projectId, image.id)
      setTags((t) => ({ ...t, [image.id]: r.tags }))
    } catch (e) {
      const detail = e instanceof ApiError ? (e.body as { detail?: string })?.detail ?? e.message : 'unreachable'
      setTags((t) => ({ ...t, [image.id]: `Could not list tags: ${detail}` }))
    }
  }

  return (
    <>
    <Breadcrumb trail={[{ label: 'Projects', to: '/projects' }, { label: projectName || 'Project', to: `/projects/${projectId}` }, { label: 'Images' }]} />
    <div className="page">
      <h1 className="page-title">Images</h1>
      <p className="page-sub">
        Container images this project runs, and the registry logins that pull them. A load test can deploy an image on its
        target machine: the machine pulls it by digest with the login, starts it, and waits until it is ready.
      </p>
      {error && <div className="banner">{error}</div>}

      <div className="card">
        <div className="section-title">Images</div>
        {images.length === 0 ? <p className="muted tiny" style={{ margin: 0 }}>No images yet.</p> : (
          <div className="runs-table-wrap">
            <table className="table">
              <thead><tr><th>Image</th><th>Repository</th><th>Login</th><th>Tags</th><th></th></tr></thead>
              <tbody>
                {images.map((image) => {
                  const t = tags[image.id]
                  return (
                    <tr key={image.id}>
                      <td>{image.name}{image.description && <div className="muted tiny">{image.description}</div>}</td>
                      <td><code className="tiny">{image.repository}</code></td>
                      <td className="tiny">{image.registry_credential ?? <span className="muted">public (no login)</span>}</td>
                      <td className="tiny">
                        {t === undefined ? <button className="btn sm ghost" onClick={() => showTags(image)}>Show tags</button>
                          : typeof t === 'string' ? <span className="muted">{t}</span>
                          : t.length === 0 ? <span className="muted">no tags</span>
                          : <span title={t.join(', ')}>{t.slice(0, 8).join(', ')}{t.length > 8 ? ` … (${t.length})` : ''}</span>}
                      </td>
                      <td style={{ textAlign: 'right' }}>
                        <button className="btn sm ghost" disabled={busy} onClick={async () => {
                          if (await confirm({ title: `Remove the image ${image.name}?`, message: 'Manifests that already pinned it keep their digest; new load tests can no longer pick it.', confirmLabel: 'Remove', tone: 'danger' })) {
                            act(() => api.deleteImage(projectId, image.id), 'Could not remove the image.')
                          }
                        }}>Remove</button>
                      </td>
                    </tr>
                  )
                })}
              </tbody>
            </table>
          </div>
        )}
        <AddImage credentials={credentials} busy={busy}
          onAdd={(body) => act(() => api.createImage(projectId, body), 'Could not add the image.')} />
      </div>

      <div className="card">
        <div className="section-title">Registry logins</div>
        <p className="muted tiny" style={{ marginTop: -6 }}>
          For a private registry, e.g. GitHub Container Registry (<code>ghcr.io</code>) with a token that can read packages
          (<code>read:packages</code>). The token is stored encrypted and never shown again; a machine receives it only while it deploys.
        </p>
        {credentials.length === 0 ? <p className="muted tiny">No logins yet.</p> : credentials.map((c) => (
          <div key={c.id} className="device-line" style={{ flexWrap: 'wrap' }}>
            <StatusDot variant={c.token_readable ? 'success' : 'danger'} label={c.token_readable ? 'Token stored' : 'Token unreadable: enter it again'} pulse={false} />
            <strong>{c.name}</strong>
            <span className="muted tiny"><code>{c.username}@{c.registry}</code> · last used {ago(c.last_used_at)}{c.images.length ? ` · used by ${c.images.length} image${c.images.length === 1 ? '' : 's'}` : ''}</span>
            {canManage && (
              <span className="end row" style={{ gap: 6 }}>
                <ReplaceToken busy={busy} onSave={(token) => act(() => api.updateRegistryCredential(projectId, c.id, { token }), 'Could not replace the token.')} />
                <button className="btn sm ghost" disabled={busy} onClick={async () => {
                  if (await confirm({ title: `Remove the login ${c.name}?`, message: 'Images that use it can no longer be pulled from a private registry until they get another login.', confirmLabel: 'Remove login', tone: 'danger' })) {
                    act(() => api.deleteRegistryCredential(projectId, c.id), 'Could not remove the login.')
                  }
                }}>Remove</button>
              </span>
            )}
          </div>
        ))}
        {canManage
          ? <AddCredential busy={busy} onAdd={(body) => act(() => api.createRegistryCredential(projectId, body), 'Could not add the login.')} />
          : <p className="muted tiny" style={{ margin: '8px 0 0' }}>Project maintainers add and replace logins.</p>}
      </div>
    </div>
    </>
  )
}

function AddImage({ credentials, busy, onAdd }: {
  credentials: RegistryCredential[]
  busy: boolean
  onAdd: (body: { name: string; repository: string; description?: string; registry_credential_id?: string | null }) => Promise<boolean>
}) {
  const [name, setName] = useState('')
  const [repository, setRepository] = useState('')
  const [credential, setCredential] = useState('')
  const registry = repository.trim().toLowerCase().split('/')[0]
  const matching = credentials.filter((c) => c.registry === registry)

  async function submit(e: FormEvent) {
    e.preventDefault()
    if (!name.trim() || !repository.trim()) return
    if (await onAdd({ name: name.trim(), repository: repository.trim(), registry_credential_id: credential || null })) {
      setName(''); setRepository(''); setCredential('')
    }
  }

  return (
    <form className="row" onSubmit={submit} style={{ flexWrap: 'wrap', alignItems: 'flex-end', gap: 10, marginTop: 12 }}>
      <div className="field" style={{ margin: 0 }}>
        <label htmlFor="img-name">Name</label>
        <input id="img-name" className="input" placeholder="PetClinic REST" value={name} onChange={(e) => setName(e.target.value)} style={{ width: 180 }} />
      </div>
      <div className="field" style={{ margin: 0, flex: '1 1 260px' }}>
        <label htmlFor="img-repo">Repository</label>
        <input id="img-repo" className="input" placeholder="ghcr.io/owner/petclinic-rest" value={repository} onChange={(e) => setRepository(e.target.value)} />
      </div>
      <div className="field" style={{ margin: 0 }}>
        <label>Login</label>
        <Select ariaLabel="Login" value={credential} onChange={setCredential} style={{ width: 200 }}
          options={[{ value: '', label: 'Public (no login)' }, ...matching.map((c) => ({ value: c.id, label: c.name, hint: `${c.username}@${c.registry}` }))]} />
      </div>
      <button className="btn" type="submit" disabled={busy || !name.trim() || !repository.trim()}>Add image</button>
    </form>
  )
}

function AddCredential({ busy, onAdd }: {
  busy: boolean
  onAdd: (body: { name: string; registry: string; username: string; token: string }) => Promise<boolean>
}) {
  const [name, setName] = useState('GitHub')
  const [registry, setRegistry] = useState('ghcr.io')
  const [username, setUsername] = useState('')
  const [token, setToken] = useState('')

  async function submit(e: FormEvent) {
    e.preventDefault()
    if (!name.trim() || !registry.trim() || !username.trim() || !token) return
    if (await onAdd({ name: name.trim(), registry: registry.trim(), username: username.trim(), token })) {
      setToken(''); setUsername('')
    }
  }

  return (
    <form className="row" onSubmit={submit} style={{ flexWrap: 'wrap', alignItems: 'flex-end', gap: 10, marginTop: 12 }} autoComplete="off">
      <div className="field" style={{ margin: 0 }}>
        <label htmlFor="cred-name">Name</label>
        <input id="cred-name" className="input" value={name} onChange={(e) => setName(e.target.value)} style={{ width: 140 }} />
      </div>
      <div className="field" style={{ margin: 0 }}>
        <label htmlFor="cred-registry">Registry</label>
        <input id="cred-registry" className="input" value={registry} onChange={(e) => setRegistry(e.target.value)} style={{ width: 140 }} />
      </div>
      <div className="field" style={{ margin: 0 }}>
        <label htmlFor="cred-user">Username</label>
        <input id="cred-user" className="input" value={username} onChange={(e) => setUsername(e.target.value)} style={{ width: 150 }} />
      </div>
      <div className="field" style={{ margin: 0, flex: '1 1 220px' }}>
        <label htmlFor="cred-token">Token</label>
        <input id="cred-token" className="input" type="password" value={token} onChange={(e) => setToken(e.target.value)} autoComplete="new-password" />
      </div>
      <button className="btn" type="submit" disabled={busy || !username.trim() || !token}>Add login</button>
    </form>
  )
}

function ReplaceToken({ busy, onSave }: { busy: boolean; onSave: (token: string) => Promise<boolean> }) {
  const [open, setOpen] = useState(false)
  const [token, setToken] = useState('')
  if (!open) return <button className="btn sm ghost" disabled={busy} onClick={() => setOpen(true)}>Replace token</button>
  return (
    <form className="row" style={{ gap: 6 }} onSubmit={async (e) => {
      e.preventDefault()
      if (token && await onSave(token)) { setOpen(false); setToken('') }
    }}>
      <input className="input sm" type="password" aria-label="New token" value={token} onChange={(e) => setToken(e.target.value)} autoComplete="new-password" />
      <button className="btn sm" type="submit" disabled={busy || !token}>Save</button>
      <button className="btn sm ghost" type="button" onClick={() => { setOpen(false); setToken('') }}>Cancel</button>
    </form>
  )
}
