import { useEffect, useState } from 'react'
import { Link } from 'react-router-dom'
import { api } from '../api/client'
import type { SeriesQueue } from '../api/types'
import { StatusDot } from './StatusDot'

/**
 * The project's series queue: the series running now and those waiting, in the
 * order they will start. Hidden when nothing is running or queued; refreshed
 * every 10 s while shown.
 */
export function SeriesQueueCard({ projectId }: { projectId: string }) {
  const [queue, setQueue] = useState<SeriesQueue | null>(null)

  useEffect(() => {
    let cancelled = false
    const load = () => api.seriesQueue(projectId).then((q) => { if (!cancelled) setQueue(q) }).catch(() => {})
    load()
    const timer = setInterval(load, 10000)
    return () => { cancelled = true; clearInterval(timer) }
  }, [projectId])

  if (!queue || (queue.active.length === 0 && queue.queued.length === 0)) return null
  const link = (e: SeriesQueue['active'][number]) => (
    <>
      <Link to={`/projects/${projectId}/manifests/${e.manifest.id}`}>{e.manifest.plan_title} · Manifest #{e.manifest.revision}</Link>
      <span className="muted tiny"> · {e.name}</span>{e.label && <span className="pill" style={{ marginLeft: 6 }}>{e.label}</span>}
    </>
  )

  return (
    <div className="card">
      <div className="section-title">Series queue</div>
      <p className="muted tiny" style={{ marginTop: 0 }}>Queued series start one at a time, in this order, once the running series ends.</p>
      <ul className="queue-list">
        {queue.active.map((e) => (
          <li key={e.id}>
            <StatusDot state="running" />
            <span>{link(e)}</span>
            <span className="muted tiny">{e.state === 'pending' ? 'starting' : `running · ${e.position} of ${e.total} runs started`}</span>
          </li>
        ))}
        {queue.queued.map((e) => (
          <li key={e.id}>
            <StatusDot state="queued" />
            <span>{link(e)}</span>
            <span className="muted tiny">#{e.queue_position} in queue · {e.total} runs</span>
          </li>
        ))}
      </ul>
    </div>
  )
}
