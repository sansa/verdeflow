import { fireEvent, render, screen, waitFor } from '@testing-library/react'
import { MemoryRouter, Route, Routes } from 'react-router-dom'
import { afterEach, describe, expect, it, vi } from 'vitest'
import { api } from '../api/client'
import type { ContainerImage, RegistryCredential } from '../api/types'
import { ConfirmProvider } from '../components/ConfirmDialog'
import { DeploymentCard } from '../components/DeploymentCard'
import { ProjectImagesPage } from './ProjectImagesPage'

const NOW = new Date().toISOString()
const login: RegistryCredential = {
  id: 'c-1', name: 'GitHub', registry: 'ghcr.io', username: 'sansa', token_readable: true,
  last_used_at: null, created_at: NOW, images: ['ghcr.io/sansa/petclinic-rest'],
}
const image: ContainerImage = {
  id: 'i-1', name: 'PetClinic REST', repository: 'ghcr.io/sansa/petclinic-rest', description: null,
  registry_credential_id: 'c-1', registry_credential: 'GitHub', created_at: NOW,
}

function renderPage(canManage = true) {
  vi.spyOn(api, 'project').mockResolvedValue({ project: { name: 'GreenArch 2027' } } as Awaited<ReturnType<typeof api.project>>)
  vi.spyOn(api, 'registryCredentials').mockResolvedValue({ credentials: [login], can_manage: canManage })
  vi.spyOn(api, 'images').mockResolvedValue({ images: [image] })
  return render(
    <MemoryRouter initialEntries={['/projects/p-1/images']}>
      <ConfirmProvider><Routes><Route path="/projects/:projectId/images" element={<ProjectImagesPage />} /></Routes></ConfirmProvider>
    </MemoryRouter>,
  )
}

afterEach(() => vi.restoreAllMocks())

describe('ProjectImagesPage', () => {
  it('lists images and logins without any token, and lists tags on request', async () => {
    const tags = vi.spyOn(api, 'imageTags').mockResolvedValue({ tags: ['latest', 'd0-d3'] })
    renderPage()
    expect(await screen.findByText('PetClinic REST')).toBeTruthy()
    expect(screen.getByText('sansa@ghcr.io')).toBeTruthy()
    fireEvent.click(screen.getByRole('button', { name: 'Show tags' }))
    await waitFor(() => expect(tags).toHaveBeenCalledWith('p-1', 'i-1'))
    expect(await screen.findByText('latest, d0-d3')).toBeTruthy()
  })

  it('adds a login with the token from a password field', async () => {
    const create = vi.spyOn(api, 'createRegistryCredential').mockResolvedValue({ credential: login })
    renderPage()
    await screen.findByText('PetClinic REST')
    const token = screen.getByLabelText('Token') as HTMLInputElement
    expect(token.type).toBe('password')
    fireEvent.change(screen.getByLabelText('Username'), { target: { value: 'sansa' } })
    fireEvent.change(token, { target: { value: 'ghp_x' } })
    fireEvent.click(screen.getByRole('button', { name: 'Add login' }))
    await waitFor(() => expect(create).toHaveBeenCalledWith('p-1', { name: 'GitHub', registry: 'ghcr.io', username: 'sansa', token: 'ghp_x' }))
  })

  it('lets only maintainers manage logins', async () => {
    renderPage(false)
    await screen.findByText('PetClinic REST')
    expect(screen.queryByRole('button', { name: 'Add login' })).toBeNull()
    expect(screen.getByText('Project maintainers add and replace logins.')).toBeTruthy()
  })
})

describe('DeploymentCard', () => {
  it('shows the pinned images, the latest deployment with its error, and deploys on request', async () => {
    vi.spyOn(api, 'deployments').mockResolvedValue({ deployments: [{
      id: 'd-1', state: 'failed', machine_identity: 'reg:host/pi-01', series_id: null, error: 'pull failed: denied',
      report: {}, images: null, created_at: NOW, claimed_at: NOW, finished_at: NOW,
    }] })
    const deploy = vi.spyOn(api, 'deploy').mockResolvedValue({ deployment: {} as never })
    render(<DeploymentCard projectId="p-1" manifestId={7} canDeploy content={{
      resources: { target: 'reg:host/pi-01' },
      target: { repository: 'ghcr.io/sansa/petclinic-rest', tag: 'd0-d3', image_ref: `sha256:${'a'.repeat(64)}`, ports: [9966],
        dependencies: [{ name: 'db', repository: 'docker.io/library/postgres', tag: '16', image_ref: `sha256:${'b'.repeat(64)}`, added_latency_ms: 1 }] },
    }} />)
    expect(screen.getByText('ghcr.io/sansa/petclinic-rest:d0-d3')).toBeTruthy()
    expect(screen.getByText('+1 ms latency')).toBeTruthy()
    expect(await screen.findByText('pull failed: denied')).toBeTruthy()
    fireEvent.click(screen.getByRole('button', { name: 'Deploy now' }))
    await waitFor(() => expect(deploy).toHaveBeenCalledWith('p-1', 7))
  })
})
