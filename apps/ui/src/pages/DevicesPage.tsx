import { useCallback, useEffect, useMemo, useState } from 'react'
import { Link, useNavigate } from 'react-router-dom'
import { api, ApiError } from '../api/client'
import type { DeviceHost } from '../api/types'
import { AddMachineDialog } from '../components/AddMachineDialog'
import { Breadcrumb } from '../components/Breadcrumb'
import { ago, availableChannels, hardwareLine, hostSlug, machineName, machineStatus, matchesFilter, matchesSearch, type MachineFilter as Filter } from '../components/deviceAgent'
import { Pagination } from '../components/Pagination'
import { Select } from '../components/Select'
import { StatusDot } from '../components/StatusDot'
import type { LegendItem } from '../components/status'
import { StatusLegend } from '../components/StatusLegend'

type View = 'table' | 'cards'

const VIEW_KEY = 'verdeflow.devices.view'
const FILTERS: { value: Filter; label: string }[] = [
  { value: 'in_service', label: 'In service' },
  { value: 'online', label: 'Online' },
  { value: 'offline', label: 'Offline or not connected' },
  { value: 'retired', label: 'Decommissioned' },
  { value: 'all', label: 'All machines' },
]
const MACHINE_LEGEND: LegendItem[] = [
  { variant: 'success', label: 'Online', pulse: true },
  { variant: 'danger', label: 'Offline' },
  { variant: 'warning', label: 'Maintenance' },
  { variant: 'neutral', label: 'Not connected or decommissioned' },
]

/**
 * The lab's machines and their status, as a paginated table or as cards. Each
 * opens its own page (details, instruments, agent tokens). Lab operators add
 * machines here; a new machine gets its agent token at once.
 */
export function DevicesPage() {
  const navigate = useNavigate()
  const [hosts, setHosts] = useState<DeviceHost[] | null>(null)
  const [canManage, setCanManage] = useState(false)
  const [error, setError] = useState<string | null>(null)
  const [adding, setAdding] = useState(false)
  const [view, setView] = useState<View>(() => (localStorage.getItem(VIEW_KEY) === 'cards' ? 'cards' : 'table'))
  const [filter, setFilter] = useState<Filter>('in_service')
  const [query, setQuery] = useState('')
  const [page, setPage] = useState(1)
  const [perPage, setPerPage] = useState(10)

  const refresh = useCallback(async () => {
    try {
      const r = await api.devices()
      setHosts(r.hosts)
      setCanManage(r.can_manage)
      setError(null)
    } catch (e) {
      setError(e instanceof ApiError ? `Could not load machines (${e.message}).` : 'Could not load machines.')
    }
  }, [])

  useEffect(() => {
    refresh()
    // Agents heartbeat every ~10 s: keep their status current while the page is open.
    const timer = window.setInterval(() => { if (!document.hidden) refresh() }, 10_000)
    return () => window.clearInterval(timer)
  }, [refresh])

  const shown = useMemo(() => (hosts ?? []).filter((h) => matchesFilter(h, filter) && matchesSearch(h, query)), [hosts, filter, query])
  const totalPages = Math.max(1, Math.ceil(shown.length / perPage))
  const current = Math.min(page, totalPages)
  const pageHosts = shown.slice((current - 1) * perPage, current * perPage)

  function chooseView(v: View) {
    setView(v)
    localStorage.setItem(VIEW_KEY, v)
  }

  return (
    <>
    <Breadcrumb trail={[{ label: 'Devices' }]} />
    <div className="page">
      <div className="page-head">
        <div className="page-head-text">
          <h1 className="page-title">Devices</h1>
          <p className="page-sub">
            Lab machines and their always-on agents. Open a machine for its details, instruments, and agent tokens.
          </p>
        </div>
        {canManage && (
          <div className="page-actions">
            <button className="btn primary" onClick={() => setAdding(true)}>Add machine</button>
          </div>
        )}
      </div>
      {error && <div className="banner">{error}</div>}

      <div className="card runs-card">
        <div className="runs-toolbar">
          <input className="input sm" type="search" placeholder="Search name, board, OS, IP…" value={query}
            onChange={(e) => { setQuery(e.target.value); setPage(1) }} aria-label="Search machines" style={{ maxWidth: 260 }} />
          <Select size="sm" ariaLabel="Show" value={filter} options={FILTERS} onChange={(v) => { setFilter(v); setPage(1) }} style={{ minWidth: 190 }} />
          <div className="segmented end" role="group" aria-label="View as">
            <button type="button" className={view === 'table' ? 'on' : ''} aria-pressed={view === 'table'} onClick={() => chooseView('table')}>Table</button>
            <button type="button" className={view === 'cards' ? 'on' : ''} aria-pressed={view === 'cards'} onClick={() => chooseView('cards')}>Cards</button>
          </div>
        </div>
        <div style={{ padding: '0 16px' }}><StatusLegend items={MACHINE_LEGEND} title="Status" /></div>

        {hosts === null ? <p className="muted tiny runs-empty">Loading…</p>
          : shown.length === 0 ? (
            <p className="muted tiny runs-empty">
              {hosts.length === 0
                ? (canManage ? 'No machines yet. Click Add machine.' : 'No machines yet.')
                : 'No machines match.'}
            </p>
          ) : view === 'table' ? (
            <div className="runs-table-wrap">
              <table className="table">
                <thead>
                  <tr>
                    <th>Machine</th><th>Status</th><th>Role</th><th>Hardware</th><th>OS</th>
                    <th style={{ textAlign: 'right' }} title="Available instrument channels / all">Instruments</th><th>Agent</th>
                  </tr>
                </thead>
                <tbody>
                  {pageHosts.map((host) => {
                    const status = machineStatus(host)
                    const slug = hostSlug(host)
                    const channels = host.instruments.reduce((n, i) => n + i.channels.length, 0)
                    return (
                      <tr key={host.resource_id} className="clickable" onClick={() => navigate(`/devices/${slug}`)}>
                        <td>
                          <div className="row" style={{ gap: 8 }}>
                            <StatusDot variant={status.variant} label={status.label} pulse={status.label === 'Online'} />
                            <div>
                              <Link to={`/devices/${slug}`} onClick={(e) => e.stopPropagation()}>{machineName(host)}</Link>
                              {machineName(host) !== slug && <div className="muted tiny"><code>{slug}</code></div>}
                            </div>
                          </div>
                        </td>
                        <td>
                          <div>{status.label}</div>
                          {host.agent?.last_seen_at && <div className="muted tiny">seen {ago(host.agent.last_seen_at)}</div>}
                        </td>
                        <td className="muted tiny">{host.role.replace(/_/g, ' ')}</td>
                        <td className="tiny">{hardwareLine(host) || <span className="muted">—</span>}</td>
                        <td className="tiny">{host.agent?.inventory?.os?.pretty_name ?? <span className="muted">—</span>}</td>
                        <td style={{ textAlign: 'right' }}>{availableChannels(host)}<span className="muted tiny"> / {channels}</span></td>
                        <td className="muted tiny">{host.agent?.info.version ? `vf-agent ${host.agent.info.version}` : '—'}</td>
                      </tr>
                    )
                  })}
                </tbody>
              </table>
            </div>
          ) : (
            <div className="card-grid machine-cards">
              {pageHosts.map((host) => <MachineCard key={host.resource_id} host={host} />)}
            </div>
          )}

        {hosts !== null && shown.length > 0 && (
          <Pagination page={current} perPage={perPage} total={shown.length} totalPages={totalPages} noun="machine"
            unfilteredTotal={shown.length !== hosts.length ? hosts.length : undefined} sizes={[10, 25, 50]}
            onPage={setPage} onPerPage={(n) => { setPerPage(n); setPage(1) }} />
        )}
      </div>
      {adding && <AddMachineDialog onClose={() => setAdding(false)} onAdded={refresh} />}
    </div>
    </>
  )
}

function MachineCard({ host }: { host: DeviceHost }) {
  const status = machineStatus(host)
  const slug = hostSlug(host)
  const instruments = host.instruments.filter((i) => i.channels.some((c) => c.state === 'available'))
  return (
    <Link to={`/devices/${slug}`} className="card machine-card">
      <div className="card-head">
        <StatusDot variant={status.variant} label={status.label} pulse={status.label === 'Online'} />
        <span className="title">{machineName(host)}</span>
        <span className="pill info end">{host.role.replace(/_/g, ' ')}</span>
      </div>
      <div className="muted tiny">
        {status.label}{host.agent?.last_seen_at ? ` · seen ${ago(host.agent.last_seen_at)}` : ''}
        {machineName(host) !== slug && <> · <code>{slug}</code></>}
      </div>
      <div className="tiny">{hardwareLine(host) || <span className="muted">No details reported yet</span>}</div>
      {host.agent?.inventory?.os?.pretty_name && <div className="muted tiny">{host.agent.inventory.os.pretty_name}</div>}
      <div className="row" style={{ gap: 6, flexWrap: 'wrap' }}>
        {instruments.length === 0
          ? <span className="muted tiny">No available instruments</span>
          : instruments.map((i) => <span key={i.resource_id} className="pill">{i.model}</span>)}
      </div>
    </Link>
  )
}
