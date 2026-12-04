import { Select } from './Select'

/** Page numbers to show: first, last, and a window around the current page, with gaps. */
function pageList(page: number, totalPages: number): (number | 'gap')[] {
  const pages = new Set([1, totalPages, page - 1, page, page + 1].filter((p) => p >= 1 && p <= totalPages))
  const sorted = [...pages].sort((a, b) => a - b)
  return sorted.flatMap((p, i) => (i > 0 && p - sorted[i - 1] > 1 ? ['gap' as const, p] : [p]))
}

/**
 * Themed pagination for a server-paged list: "Showing 26–50 of 312 runs
 * (filtered from 400)", page buttons with gaps, previous/next, and a page-size
 * choice.
 */
export function Pagination({ page, perPage, total, totalPages, unfilteredTotal, noun, onPage, onPerPage, sizes = [25, 50, 100] }: {
  page: number
  perPage: number
  total: number
  totalPages: number
  unfilteredTotal?: number // when filtered: the total before filtering
  noun: string
  onPage: (page: number) => void
  onPerPage: (perPage: number) => void
  sizes?: number[]
}) {
  const first = total === 0 ? 0 : (page - 1) * perPage + 1
  const last = Math.min(total, page * perPage)
  const plural = (n: number) => `${n.toLocaleString()} ${noun}${n === 1 ? '' : 's'}`
  return (
    <nav className="pagination" aria-label="Pagination">
      <span className="muted tiny" aria-live="polite">
        Showing {first.toLocaleString()}–{last.toLocaleString()} of {plural(total)}
        {unfilteredTotal !== undefined && unfilteredTotal !== total ? ` (filtered from ${unfilteredTotal.toLocaleString()})` : ''}
      </span>
      <div className="pagination-pages">
        <button type="button" className="btn sm ghost" disabled={page <= 1} onClick={() => onPage(page - 1)} aria-label="Previous page">‹ Prev</button>
        {pageList(page, totalPages).map((p, i) => p === 'gap'
          ? <span key={`gap-${i}`} className="muted tiny" aria-hidden="true">…</span>
          : (
            <button key={p} type="button" className={`btn sm page-btn${p === page ? ' current' : ''}`} aria-current={p === page ? 'page' : undefined}
              aria-label={`Page ${p}`} onClick={() => onPage(p)}>{p}</button>
          ))}
        <button type="button" className="btn sm ghost" disabled={page >= totalPages} onClick={() => onPage(page + 1)} aria-label="Next page">Next ›</button>
      </div>
      <div className="row" style={{ gap: 6 }}>
        <span className="muted tiny">Per page</span>
        <Select size="sm" ariaLabel="Per page" value={String(perPage)} onChange={(v) => onPerPage(Number(v))} style={{ minWidth: 72 }}
          options={sizes.map((n) => ({ value: String(n), label: String(n) }))} />
      </div>
    </nav>
  )
}
