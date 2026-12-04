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
    cpu?.governor ? `${cpu.governor} governor` : null,
  ].filter(Boolean).join(' · ')
  const rows: [string, string | null | undefined][] = [
    ['Board', [inv.board?.model, inv.board?.revision ? `rev ${inv.board.revision}` : null].filter(Boolean).join(' · ')],
    ['OS', inv.os?.pretty_name],
    ['Kernel', [inv.os?.kernel, inv.arch].filter(Boolean).join(' · ')],
    ['CPU', cpuText],
    ['Memory', [gb(inv.memory?.total_bytes), inv.memory?.swap_total_bytes ? `swap ${gb(inv.memory.swap_total_bytes)}` : null].filter(Boolean).join(' · ')],
    ['Firmware', inv.firmware?.version],
    ['Throttled', inv.firmware?.throttled],
    ['Runtimes', [inv.runtimes?.python, inv.runtimes?.java, inv.runtimes?.docker].filter(Boolean).join(' · ')],
  ]
  return rows.filter((r): r is [string, string] => !!r[1])
}
