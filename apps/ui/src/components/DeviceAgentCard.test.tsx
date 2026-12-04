import { fireEvent, render, screen, waitFor } from '@testing-library/react'
import { afterEach, describe, expect, it, vi } from 'vitest'
import { api } from '../api/client'
import type { DeviceHost } from '../api/types'
import { ConfirmProvider } from './ConfirmDialog'
import { DeviceAgentCard } from './DeviceAgentCard'
import { agentStatus, inventoryRows } from './deviceAgent'

const NOW = new Date().toISOString()

function pi(over: Partial<NonNullable<DeviceHost['agent']>> = {}): DeviceHost {
  return {
    resource_id: 'reg:host/pi-01', role: 'collector', state: 'available', instruments: [],
    agent: {
      online: true, last_seen_at: NOW, heartbeat_interval_s: 10, inventory_at: NOW, refresh_pending: false,
      info: { version: '0.1.0', hostname: 'dataslingpi', ip: '10.178.178.70', running: [] },
      inventory: {
        hostname: 'dataslingpi', arch: 'aarch64',
        os: { pretty_name: 'Debian GNU/Linux 12 (bookworm)', id: 'debian', version_id: '12', kernel: '6.6.51+rpt-rpi-2712' },
        board: { model: 'Raspberry Pi 5 Model B Rev 1.0', revision: 'd04170' },
        cpu: { model: 'Cortex-A76', vendor: 'ARM', logical_cores: 4, max_mhz: 2400, min_mhz: 1500, governor: 'ondemand' },
        memory: { total_bytes: 8 * 1024 ** 3, swap_total_bytes: null },
        firmware: { version: null, throttled: 'throttled=0x0' },
        runtimes: { python: 'Python 3.11.2', java: null, docker: null },
        sources: [
          { kind: 'pi5_pmic', available: true, detail: 'vcgencmd pmic_read_adc reports rail currents and voltages' },
          { kind: 'powerjoular', available: true, detail: '/usr/bin/powerjoular (powerjoular.service active)' },
          { kind: 'codecarbon', available: false, detail: 'python module codecarbon not importable with python3' },
        ],
      },
      tokens: [{ id: 't-1', name: 'pi-01 agent', created_at: NOW, last_used_at: NOW, revoked_at: null }],
      ...over,
    },
  }
}

function renderCard(host: DeviceHost, canManage = true) {
  const act = vi.fn(async (fn: () => Promise<unknown>) => { await fn() })
  render(<ConfirmProvider><DeviceAgentCard host={host} canManage={canManage} busy={false} act={act} controlPlane="10.178.178.62:3000" /></ConfirmProvider>)
  return act
}

afterEach(() => vi.restoreAllMocks())

describe('agentStatus', () => {
  it('is online while the agent heartbeats, offline once it stops, and absent without a token', () => {
    expect(agentStatus(pi()).label).toBe('Online')
    expect(agentStatus(pi({ online: false })).label).toBe('Offline')
    expect(agentStatus(pi({ online: false, last_seen_at: null })).label).toBe('Waiting for the agent')
    expect(agentStatus(pi({ online: false, last_seen_at: null, tokens: [] })).label).toBe('No agent')
  })
})

describe('inventoryRows', () => {
  it('summarizes board, OS, kernel, CPU, and memory, leaving unknowns out', () => {
    const rows = Object.fromEntries(inventoryRows(pi().agent!.inventory))
    expect(rows.Board).toBe('Raspberry Pi 5 Model B Rev 1.0 · rev d04170')
    expect(rows.CPU).toBe('Cortex-A76 · 4 cores · max 2400 MHz · ondemand governor')
    expect(rows.Memory).toBe('8.0 GB')
    expect(rows.Kernel).toBe('6.6.51+rpt-rpi-2712 · aarch64')
    expect(rows.Firmware).toBeUndefined()
  })
})

describe('DeviceAgentCard', () => {
  it('lists detected sources and adds one as an instrument', async () => {
    const commission = vi.spyOn(api, 'commissionSource').mockResolvedValue({ channel: { resource_id: 'reg:channel/pi-01-powerjoular', state: 'available', instrument: 'x' } })
    renderCard(pi())
    expect(screen.getByText('Raspberry Pi 5 PMIC')).toBeTruthy()
    expect(screen.getByText(/hardware measured · board DC rails · vcgencmd/)).toBeTruthy()
    const buttons = screen.getAllByRole('button', { name: 'Add as instrument' })
    expect(buttons).toHaveLength(2) // PMIC and PowerJoular; CodeCarbon was not found
    fireEvent.click(buttons[1])
    await waitFor(() => expect(commission).toHaveBeenCalledWith('pi-01', 'powerjoular'))
  })

  it('shows a new token once, with the install steps', async () => {
    vi.spyOn(api, 'createDeviceToken').mockResolvedValue({
      token: { id: 't-2', name: 'pi-01 agent', created_at: NOW, last_used_at: null, revoked_at: null },
      secret: 'vfdev_secret', machine_identity: 'reg:host/pi-01',
    })
    renderCard(pi())
    fireEvent.click(screen.getByRole('button', { name: 'Create another token' }))
    await waitFor(() => expect((screen.getByLabelText('New agent token') as HTMLInputElement).value).toBe('vfdev_secret'))
    expect(screen.getByText(/install-device-agent\.sh --control-plane 10\.178\.178\.62:3000/)).toBeTruthy()
  })

  it('asks the agent to refresh, and hides management from non-operators', async () => {
    const refresh = vi.spyOn(api, 'refreshDevice').mockResolvedValue({ requested_at: NOW, agent_online: true })
    renderCard(pi())
    fireEvent.click(screen.getByRole('button', { name: 'Refresh' }))
    await waitFor(() => expect(refresh).toHaveBeenCalledWith('pi-01'))
  })

  it('shows no token or commissioning controls to a researcher', () => {
    renderCard(pi(), false)
    expect(screen.queryByRole('button', { name: 'Add as instrument' })).toBeNull()
    expect(screen.queryByText('Agent tokens')).toBeNull()
    expect(screen.getByText('dataslingpi')).toBeTruthy()
  })
})
