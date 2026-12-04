import { fireEvent, render, screen, waitFor, within } from '@testing-library/react'
import { MemoryRouter, Route, Routes } from 'react-router-dom'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { api } from '../api/client'
import type { DeviceHost } from '../api/types'
import { ConfirmProvider } from '../components/ConfirmDialog'
import { agentStatus, inventoryRows, machineStatus, matchesFilter, matchesSearch } from '../components/deviceAgent'
import { DevicesPage } from './DevicesPage'
import { MachineDetailPage } from './MachineDetailPage'

const NOW = new Date().toISOString()

function machine(slug: string, over: Partial<DeviceHost> = {}, agent: Partial<NonNullable<DeviceHost['agent']>> = {}): DeviceHost {
  return {
    resource_id: `reg:host/${slug}`, slug, role: 'target', state: 'available', created_at: NOW,
    instruments: [
      { resource_id: `reg:instrument/${slug}-pi5-pmic`, auto: true, model: 'Raspberry Pi 5 PMIC', serial: null, driver: 'pi5_pmic', connection: {}, state: 'available',
        channels: [{ resource_id: `reg:channel/${slug}-pi5-pmic`, state: 'available', version: 1, measurement_class: 'hardware_measured', observable: 'power', boundary: 'dc_rail', last_seen_at: null, last_seen_by: null }] },
    ],
    agent: {
      online: true, last_seen_at: NOW, heartbeat_interval_s: 10, inventory_at: NOW, refresh_pending: false,
      info: { version: '0.1.0', hostname: `${slug}-host`, ip: '10.0.0.7', running: [] },
      inventory: {
        hostname: `${slug}-host`, arch: 'aarch64',
        os: { pretty_name: 'Debian GNU/Linux 12 (bookworm)', id: 'debian', version_id: '12', kernel: '6.6.51+rpt-rpi-2712' },
        board: { model: 'Raspberry Pi 5 Model B Rev 1.0', revision: 'd04170' },
        cpu: { model: 'Cortex-A76', vendor: 'ARM', logical_cores: 4, max_mhz: 2400, min_mhz: 1500, governor: 'ondemand' },
        memory: { total_bytes: 8 * 1024 ** 3, swap_total_bytes: null },
        firmware: { version: null, throttled: 'throttled=0x0' },
        runtimes: { python: 'Python 3.11.2', java: null, docker: null },
        sources: [
          { kind: 'pi5_pmic', available: true, detail: 'vcgencmd pmic_read_adc reports rail currents and voltages' },
          { kind: 'codecarbon', available: false, detail: 'python module codecarbon not importable with python3' },
        ],
      },
      tokens: [{ id: 't-1', name: `${slug} agent`, created_at: NOW, last_used_at: NOW, revoked_at: null }],
      ...agent,
    },
    ...over,
  }
}

afterEach(() => vi.restoreAllMocks())
beforeEach(() => localStorage.clear())

describe('machine helpers', () => {
  it('derive the status from the lifecycle state and the agent', () => {
    expect(machineStatus(machine('a')).label).toBe('Online')
    expect(machineStatus(machine('a', {}, { online: false })).label).toBe('Offline')
    expect(machineStatus(machine('a', { state: 'retired' })).label).toBe('Decommissioned')
    expect(agentStatus(machine('a', {}, { online: false, last_seen_at: null, tokens: [] })).label).toBe('No agent')
  })

  it('filter and search machines', () => {
    const offline = machine('b', {}, { online: false })
    const retired = machine('c', { state: 'retired' })
    expect([machine('a'), offline, retired].filter((h) => matchesFilter(h, 'in_service')).map((h) => h.slug)).toEqual(['a', 'b'])
    expect(matchesFilter(offline, 'offline')).toBe(true)
    expect(matchesFilter(retired, 'retired')).toBe(true)
    expect(matchesSearch(machine('a'), 'cortex')).toBe(true)
    expect(matchesSearch(machine('a'), '10.0.0.7')).toBe(true)
    expect(matchesSearch(machine('a'), 'x86')).toBe(false)
  })

  it('summarize the inventory, leaving unknowns out', () => {
    const inv = { ...machine('a').agent!.inventory,
      cpu: { ...machine('a').agent!.inventory.cpu!, scaling_max_mhz: 2000 },
      storage: { root_device: '/dev/nvme0n1p2', filesystem: 'ext4', kind: 'nvme' as const, model: 'Samsung SSD 980 500GB', size_bytes: 500e9 } }
    const capped = Object.fromEntries(inventoryRows(inv))
    expect(capped.CPU).toBe('Cortex-A76 · 4 cores · max 2400 MHz · capped at 2000 MHz · ondemand governor')
    expect(capped.Storage).toBe('NVMe · Samsung SSD 980 500GB · 500 GB · ext4 on /dev/nvme0n1p2')
    const rows = Object.fromEntries(inventoryRows(machine('a').agent!.inventory))
    expect(rows.CPU).toBe('Cortex-A76 · 4 cores · max 2400 MHz · ondemand governor')
    expect(rows.Memory).toBe('8.0 GB')
    expect(rows.Firmware).toBeUndefined()
  })
})

function renderList() {
  return render(
    <MemoryRouter initialEntries={['/devices']}>
      <ConfirmProvider>
        <Routes>
          <Route path="/devices" element={<DevicesPage />} />
          <Route path="/devices/:slug" element={<div>detail page</div>} />
        </Routes>
      </ConfirmProvider>
    </MemoryRouter>,
  )
}

describe('DevicesPage', () => {
  it('lists machines in a paginated table and switches to cards', async () => {
    const hosts = Array.from({ length: 12 }, (_, i) => machine(`pi-${String(i + 1).padStart(2, '0')}`))
    vi.spyOn(api, 'devices').mockResolvedValue({ hosts, can_manage: true })
    renderList()
    await screen.findByText('pi-01-host')
    expect(screen.getAllByRole('row')).toHaveLength(11) // header + 10 per page
    expect(screen.getByText(/Showing 1–10 of 12 machines/)).toBeTruthy()

    fireEvent.click(screen.getByRole('button', { name: 'Page 2' }))
    expect(screen.getByText('pi-12-host')).toBeTruthy()

    fireEvent.click(screen.getByRole('button', { name: 'Cards' }))
    expect(screen.queryByRole('table')).toBeNull()
    expect(localStorage.getItem('verdeflow.devices.view')).toBe('cards')
  })

  it('hides decommissioned machines until asked', async () => {
    vi.spyOn(api, 'devices').mockResolvedValue({ hosts: [machine('live'), machine('old', { state: 'retired' })], can_manage: false })
    renderList()
    await screen.findByText('live-host')
    expect(screen.queryByText('old-host')).toBeNull()
    expect(screen.queryByRole('button', { name: 'Add machine' })).toBeNull()
  })

  it('adds a machine and shows its token once', async () => {
    vi.spyOn(api, 'devices').mockResolvedValue({ hosts: [], can_manage: true })
    const create = vi.spyOn(api, 'createHost').mockResolvedValue({
      host: { resource_id: 'reg:host/pi-09', slug: 'pi-09', role: 'target', state: 'planned' }, secret: 'vfdev_new',
    })
    renderList()
    fireEvent.click(await screen.findByRole('button', { name: 'Add machine' }))
    const dialog = screen.getByRole('dialog')
    fireEvent.change(within(dialog).getByLabelText('Name'), { target: { value: 'pi-09' } })
    fireEvent.click(within(dialog).getByRole('button', { name: 'Add and create token' }))
    await waitFor(() => expect(create).toHaveBeenCalledWith('pi-09', 'target', true))
    expect(((await screen.findByLabelText('New agent token')) as HTMLInputElement).value).toBe('vfdev_new')
    expect(screen.getByText(/install-device-agent\.sh --control-plane/)).toBeTruthy()
  })

  it('refuses an invalid machine name', async () => {
    vi.spyOn(api, 'devices').mockResolvedValue({ hosts: [], can_manage: true })
    renderList()
    fireEvent.click(await screen.findByRole('button', { name: 'Add machine' }))
    fireEvent.change(screen.getByLabelText('Name'), { target: { value: 'pi 01' } })
    expect(screen.getByText('Letters, digits, - and _ only.')).toBeTruthy()
    expect((screen.getByRole('button', { name: 'Add and create token' }) as HTMLButtonElement).disabled).toBe(true)
  })
})

function renderDetail() {
  return render(
    <MemoryRouter initialEntries={['/devices/pi-01']}>
      <ConfirmProvider>
        <Routes><Route path="/devices/:slug" element={<MachineDetailPage />} /></Routes>
      </ConfirmProvider>
    </MemoryRouter>,
  )
}

describe('MachineDetailPage', () => {
  it('shows the system details, detected sources, and instruments', async () => {
    const host = machine('pi-01')
    host.instruments.push({ resource_id: 'reg:instrument/pi-01-otii', auto: false, model: 'Otii Arc Pro', serial: 'X1', driver: null, connection: {}, state: 'available', channels: [] })
    vi.spyOn(api, 'deviceHost').mockResolvedValue({ host, can_manage: true })
    renderDetail()
    expect(await screen.findByText('Cortex-A76 · 4 cores · max 2400 MHz · ondemand governor')).toBeTruthy()
    expect(screen.getByText(/added automatically/)).toBeTruthy()
    expect(screen.getByText(/added by hand/)).toBeTruthy()
    expect(screen.getByText('No channels yet: add one below.')).toBeTruthy()
    expect(screen.getByText('Add an instrument by hand')).toBeTruthy()
  })

  it('decommissions after confirming', async () => {
    vi.spyOn(api, 'deviceHost').mockResolvedValue({ host: machine('pi-01'), can_manage: true })
    const decommission = vi.spyOn(api, 'decommissionHost').mockResolvedValue({ host: { resource_id: 'reg:host/pi-01', state: 'retired' } })
    renderDetail()
    fireEvent.click(await screen.findByRole('button', { name: 'Decommission' }))
    const dialog = await screen.findByRole('alertdialog')
    fireEvent.click(within(dialog).getByRole('button', { name: 'Decommission' }))
    await waitFor(() => expect(decommission).toHaveBeenCalledWith('pi-01'))
  })

  it('offers no management to a researcher', async () => {
    vi.spyOn(api, 'deviceHost').mockResolvedValue({ host: machine('pi-01'), can_manage: false })
    renderDetail()
    await screen.findByText('Cortex-A76 · 4 cores · max 2400 MHz · ondemand governor')
    expect(screen.queryByRole('button', { name: 'Decommission' })).toBeNull()
    expect(screen.queryByText('Agent tokens')).toBeNull()
  })
})
