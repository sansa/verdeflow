// Helpers for the Devices page's machine cards (DeviceAgentCard): source
// names, relative times, the agent's status, and the inventory summary.
import type { DeviceHost, DeviceInventory } from '../api/types'
import type { Variant } from './status'

/** Readable names for the measurement sources an agent can detect. */
export const SOURCE_LABELS: Record<string, string> = {
  pi5_pmic: 'Raspberry Pi 5 PMIC',
  powerjoular: 'PowerJoular',
  codecarbon: 'CodeCarbon',
  rapl: 'Intel RAPL',
  utilization_tdp: 'CPU utilization × TDP',
}

export const SOURCE_TRUST: Record<string, string> = {
  pi5_pmic: 'hardware measured · board DC rails',
  powerjoular: 'software estimate · CPU power model',
  codecarbon: 'software estimate · host energy model',
  rapl: 'software estimate · CPU package counter',
  utilization_tdp: 'software estimate · utilization × TDP',
}

export function ago(iso: string | null | undefined, now = Date.now()): string {
  if (!iso) return 'never'
  const secs = Math.max(0, Math.round((now - new Date(iso).getTime()) / 1000))
  if (secs < 60) return `${secs}s ago`
  if (secs < 3600) return `${Math.round(secs / 60)}m ago`
  if (secs < 86_400) return `${Math.round(secs / 3600)}h ago`
  return `${Math.round(secs / 86_400)}d ago`
}

/** The agent's status: online while it heartbeats, offline once it stops. */
export function agentStatus(host: DeviceHost): { variant: Variant; label: string } {
  const agent = host.agent
  if (!agent || (!agent.last_seen_at && agent.tokens.every((t) => t.revoked_at))) return { variant: 'neutral', label: 'No agent' }
  if (agent.online) return { variant: 'success', label: 'Online' }
  if (!agent.last_seen_at) return { variant: 'neutral', label: 'Waiting for the agent' }
  return { variant: 'danger', label: 'Offline' }
}

const STORAGE_KINDS: Record<string, string> = { nvme: 'NVMe', sd_or_emmc: 'SD card or eMMC', usb_or_sata: 'USB or SATA disk', other: 'other' }

function storageText(inv: DeviceInventory): string | null {
  const s = inv.storage
  if (!s) return null
  return [STORAGE_KINDS[s.kind] ?? s.kind, s.model, typeof s.size_bytes === 'number' ? `${Math.round(s.size_bytes / 1e9)} GB` : null, `${s.filesystem} on ${s.root_device}`]
    .filter(Boolean).join(' · ')
}

function gb(bytes: number | null | undefined): string | null {
  return typeof bytes === 'number' ? `${(bytes / 1024 ** 3).toFixed(1)} GB` : null
}

/** The inventory rows worth showing, in reading order; unknown values are left out. */
export function inventoryRows(inv: DeviceInventory): [string, string][] {
  const cpu = inv.cpu
  const cpuText = [
    cpu?.model,
    cpu?.logical_cores ? `${cpu.logical_cores} cores` : null,
    cpu?.max_mhz ? `max ${Math.round(cpu.max_mhz)} MHz` : null,
    cpu?.scaling_max_mhz && cpu.max_mhz && cpu.scaling_max_mhz < cpu.max_mhz ? `capped at ${Math.round(cpu.scaling_max_mhz)} MHz` : null,
    cpu?.governor ? `${cpu.governor} governor` : null,
  ].filter(Boolean).join(' · ')
  const rows: [string, string | null | undefined][] = [
    ['Board', [inv.board?.model, inv.board?.revision ? `rev ${inv.board.revision}` : null].filter(Boolean).join(' · ')],
    ['OS', inv.os?.pretty_name],
    ['Kernel', [inv.os?.kernel, inv.arch].filter(Boolean).join(' · ')],
    ['CPU', cpuText],
    ['Storage', storageText(inv)],
    ['Memory', [gb(inv.memory?.total_bytes), inv.memory?.swap_total_bytes ? `swap ${gb(inv.memory.swap_total_bytes)}` : null].filter(Boolean).join(' · ')],
    ['Firmware', inv.firmware?.version],
    ['Throttled', inv.firmware?.throttled],
    ['Runtimes', [inv.runtimes?.python, inv.runtimes?.java, inv.runtimes?.docker].filter(Boolean).join(' · ')],
  ]
  return rows.filter((r): r is [string, string] => !!r[1])
}

export function hostSlug(host: DeviceHost): string {
  return host.slug ?? host.resource_id.replace(/^reg:host\//, '')
}

/** The name to show for a machine: the hostname its agent reported, else its slug. */
export function machineName(host: DeviceHost): string {
  return host.agent?.inventory?.hostname || host.agent?.info.hostname || hostSlug(host)
}

/** One line about the hardware, for lists: board, or CPU when there is no board model. */
export function hardwareLine(host: DeviceHost): string {
  const inv = host.agent?.inventory ?? {}
  const cpu = inv.cpu
  const memory = typeof inv.memory?.total_bytes === 'number' ? `${Math.round(inv.memory.total_bytes / 1024 ** 3)} GB` : null
  const base = inv.board?.model ?? cpu?.model ?? null
  return [base, cpu?.logical_cores ? `${cpu.logical_cores} cores` : null, memory].filter(Boolean).join(' · ')
}

/** Available instrument channels on a machine (what a manifest can measure with). */
export function availableChannels(host: DeviceHost): number {
  return host.instruments.reduce((n, i) => n + i.channels.filter((c) => c.state === 'available').length, 0)
}

/** The machine's overall status for lists: decommissioned, or its agent's status. */
export function machineStatus(host: DeviceHost): { variant: Variant; label: string } {
  if (host.state === 'retired') return { variant: 'neutral', label: 'Decommissioned' }
  if (host.state === 'maintenance' || host.state === 'quarantined') return { variant: 'warning', label: host.state === 'maintenance' ? 'Maintenance' : 'Quarantined' }
  return agentStatus(host)
}

export type MachineFilter = 'in_service' | 'online' | 'offline' | 'retired' | 'all'

export function matchesFilter(host: DeviceHost, filter: MachineFilter): boolean {
  const retired = host.state === 'retired'
  switch (filter) {
    case 'in_service': return !retired
    case 'online': return !retired && !!host.agent?.online
    case 'offline': return !retired && !host.agent?.online
    case 'retired': return retired
    default: return true
  }
}

export function matchesSearch(host: DeviceHost, query: string): boolean {
  const q = query.trim().toLowerCase()
  if (!q) return true
  const inv = host.agent?.inventory
  return [hostSlug(host), machineName(host), host.role, inv?.board?.model, inv?.cpu?.model, inv?.os?.pretty_name, host.agent?.info.ip]
    .some((v) => v?.toLowerCase().includes(q))
}


/** Where a device agent reaches this control plane (the API port on this host). */
export function controlPlaneAddress(): string {
  return `${window.location.hostname === 'localhost' ? '<this-machine-ip>' : window.location.hostname}:3000`
}
