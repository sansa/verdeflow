import { StatusDot } from './StatusDot'
import type { LegendItem } from './status'

/** A compact key explaining what the status dots on a page mean. */
export function StatusLegend({ items, title = 'Status' }: { items: LegendItem[]; title?: string }) {
  return (
    <div className="status-legend" role="list" aria-label={`${title} legend`}>
      <span className="status-legend-title">{title}</span>
      {items.map((item) => (
        <span key={item.label} className="status-legend-item" role="listitem">
          <StatusDot variant={item.variant} label={item.label} pulse={item.pulse ?? false} />
          {item.label}
        </span>
      ))}
    </div>
  )
}
