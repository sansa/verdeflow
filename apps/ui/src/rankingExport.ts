// The request ranking as an image for use in other documents: a self-contained SVG
// (white background, print-friendly colours, whatever the UI theme) and a PNG
// rendered from it at 2x. Built from the same ranked rows the card shows.

export interface FigureRow {
  rank: number
  name: string
  method: string | null
  path: string | null
  value: number | null
  valueText: string
  /** 95% CI bounds of the value (mean view of a value with one). */
  ciLo?: number | null
  ciHi?: number | null
  /** 0 = best .. 1 = worst in this view, for the bar colour. */
  badness: number
  /** Secondary facts, e.g. "p95 85.7 ms · 20 req/s". */
  extra?: string
  badge?: 'Worst' | 'Best' | null
}

export interface Figure {
  title: string
  subtitle?: string
  rows: FigureRow[]
  unit: string // axis unit, e.g. "mJ"
  caption?: string
  credit: boolean // "Measured with VerdeFlow"
}

const W = 960
const LEFT = 24
const NAME_W = 390
const BAR_X = LEFT + NAME_W
const BAR_W = 320
const VALUE_X = BAR_X + BAR_W + 16
const ROW_H = 44
const FONT = "Inter, 'Helvetica Neue', Arial, sans-serif"
const MONO = "'JetBrains Mono', Menlo, Consolas, monospace"
const BRAND = '#1a6b3c'

export function escapeXml(text: string): string {
  return text.replace(/[<>&'"]/g, (c) => ({ '<': '&lt;', '>': '&gt;', '&': '&amp;', "'": '&apos;', '"': '&quot;' })[c]!)
}

/** Green (best) → amber → red (worst), as in the card, but print-safe. */
export function heatColour(t: number): string {
  const clamp = Math.min(1, Math.max(0, t))
  return `hsl(${Math.round(130 - clamp * 130)}, 62%, 42%)`
}

/** Splits text into lines of at most `max` characters, at word boundaries. */
export function wrap(text: string, max: number): string[] {
  const lines: string[] = []
  let line = ''
  for (const word of text.split(/\s+/).filter(Boolean)) {
    if (line && (line + ' ' + word).length > max) {
      lines.push(line)
      line = word
    } else {
      line = line ? `${line} ${word}` : word
    }
  }
  if (line) lines.push(line)
  return lines
}

/** A few round tick values covering [lo, hi]. */
export function ticks(lo: number, hi: number, count = 5): number[] {
  const span = hi - lo || Math.abs(hi) || 1
  const raw = span / (count - 1)
  const mag = 10 ** Math.floor(Math.log10(raw))
  const step = [1, 2, 2.5, 5, 10].map((m) => m * mag).find((s) => s >= raw) ?? raw
  const start = Math.floor(lo / step) * step
  const end = Math.ceil(hi / step) * step // the last tick is at or beyond the largest value
  const out: number[] = []
  for (let v = start; v <= end + step * 1e-9; v += step) out.push(Number(v.toFixed(10)))
  return out
}

export function rankingSvg(fig: Figure): string {
  const values = fig.rows.flatMap((r) => [r.value, r.ciLo, r.ciHi]).filter((v): v is number => typeof v === 'number' && Number.isFinite(v))
  const axis = ticks(Math.min(0, ...values), Math.max(0, ...values))
  const lo = axis[0]
  const hi = axis[axis.length - 1]
  const x = (v: number) => BAR_X + ((v - lo) / (hi - lo || 1)) * BAR_W
  const top = fig.subtitle ? 74 : 56
  const tableH = fig.rows.length * ROW_H
  const axisY = top + tableH + 6
  const captionLines = fig.caption ? wrap(fig.caption, 150) : []
  const height = axisY + 30 + captionLines.length * 15 + (fig.credit ? 24 : 8)

  const parts: string[] = []
  parts.push(`<svg xmlns="http://www.w3.org/2000/svg" width="${W}" height="${height}" viewBox="0 0 ${W} ${height}" font-family="${FONT}">`)
  parts.push(`<rect width="100%" height="100%" fill="#ffffff"/>`)
  parts.push(`<text x="${LEFT}" y="30" font-size="17" font-weight="600" fill="#111827">${escapeXml(fig.title)}</text>`)
  if (fig.subtitle) parts.push(`<text x="${LEFT}" y="52" font-size="12" fill="#4b5563">${escapeXml(fig.subtitle)}</text>`)

  // Row shading first, so the grid and bars are drawn over it.
  fig.rows.forEach((_, i) => {
    if (i % 2 === 1) parts.push(`<rect x="${LEFT - 8}" y="${top + i * ROW_H - 6}" width="${W - 2 * LEFT + 16}" height="${ROW_H}" fill="#f9fafb"/>`)
  })
  // Grid and axis.
  for (const t of axis) {
    const tx = x(t)
    parts.push(`<line x1="${tx.toFixed(1)}" y1="${top - 6}" x2="${tx.toFixed(1)}" y2="${axisY}" stroke="${t === 0 ? '#9ca3af' : '#e5e7eb'}" stroke-width="1"/>`)
    parts.push(`<text x="${tx.toFixed(1)}" y="${axisY + 16}" font-size="11" fill="#6b7280" text-anchor="middle">${escapeXml(formatTick(t))}</text>`)
  }
  parts.push(`<text x="${BAR_X + BAR_W}" y="${axisY + 30}" font-size="11" fill="#6b7280" text-anchor="end">${escapeXml(fig.unit)}</text>`)

  fig.rows.forEach((r, i) => {
    const y = top + i * ROW_H
    parts.push(`<text x="${LEFT}" y="${y + 14}" font-size="12" fill="#6b7280">${r.rank}</text>`)
    parts.push(`<text x="${LEFT + 22}" y="${y + 14}" font-size="13" font-weight="600" fill="#111827">${escapeXml(r.name)}${r.badge ? ` <tspan font-size="11" fill="${r.badge === 'Worst' ? '#b42318' : BRAND}">(${r.badge.toLowerCase()})</tspan>` : ''}</text>`)
    const route = [r.method, r.path].filter(Boolean).join(' ')
    if (route) parts.push(`<text x="${LEFT + 22}" y="${y + 31}" font-size="10.5" font-family="${MONO}" fill="#6b7280">${escapeXml(truncate(route, 58))}</text>`)
    if (r.value !== null && Number.isFinite(r.value)) {
      const x0 = x(Math.min(0, r.value))
      const x1 = x(Math.max(0, r.value))
      parts.push(`<rect x="${x0.toFixed(1)}" y="${y + 4}" width="${Math.max(1, x1 - x0).toFixed(1)}" height="18" rx="2" fill="${heatColour(r.badness)}"/>`)
      if (typeof r.ciLo === 'number' && typeof r.ciHi === 'number' && Number.isFinite(r.ciLo) && Number.isFinite(r.ciHi)) {
        const a = x(r.ciLo)
        const b = x(r.ciHi)
        const cy = y + 13
        parts.push(`<line x1="${a.toFixed(1)}" y1="${cy}" x2="${b.toFixed(1)}" y2="${cy}" stroke="#111827" stroke-width="1.4"/>`)
        parts.push(`<line x1="${a.toFixed(1)}" y1="${cy - 6}" x2="${a.toFixed(1)}" y2="${cy + 6}" stroke="#111827" stroke-width="1.4"/>`)
        parts.push(`<line x1="${b.toFixed(1)}" y1="${cy - 6}" x2="${b.toFixed(1)}" y2="${cy + 6}" stroke="#111827" stroke-width="1.4"/>`)
      }
    }
    parts.push(`<text x="${VALUE_X}" y="${y + 17}" font-size="13" font-weight="600" fill="#111827">${escapeXml(r.valueText)}</text>`)
    if (r.extra) parts.push(`<text x="${VALUE_X}" y="${y + 33}" font-size="11" fill="#6b7280">${escapeXml(r.extra)}</text>`)
  })

  captionLines.forEach((line, i) => {
    parts.push(`<text x="${LEFT}" y="${axisY + 50 + i * 15}" font-size="11" fill="#4b5563">${escapeXml(line)}</text>`)
  })
  if (fig.credit) {
    parts.push(`<text x="${W - LEFT}" y="${height - 10}" font-size="11" fill="${BRAND}" text-anchor="end" font-weight="600">Measured with VerdeFlow</text>`)
  }
  parts.push('</svg>')
  return parts.join('\n')
}

function formatTick(v: number): string {
  return Math.abs(v) >= 100 ? v.toFixed(0) : Number(v.toFixed(2)).toString()
}

function truncate(text: string, max: number): string {
  return text.length <= max ? text : `${text.slice(0, max - 1)}…`
}

/** A file name from a title: lowercase words joined by dashes. */
export function fileBase(text: string): string {
  return text.toLowerCase().normalize('NFKD').replace(/[^a-z0-9]+/g, '-').replace(/^-+|-+$/g, '').slice(0, 80) || 'ranking'
}

function download(blob: Blob, name: string) {
  const url = URL.createObjectURL(blob)
  const a = document.createElement('a')
  a.href = url
  a.download = name
  document.body.appendChild(a)
  a.click()
  a.remove()
  setTimeout(() => URL.revokeObjectURL(url), 1000)
}

export function downloadSvg(svg: string, name: string) {
  download(new Blob([svg], { type: 'image/svg+xml' }), `${name}.svg`)
}

/** Renders the SVG onto a canvas at `scale` and downloads it as PNG. */
export function downloadPng(svg: string, name: string, scale = 2): Promise<void> {
  return new Promise((resolve, reject) => {
    const img = new Image()
    const url = URL.createObjectURL(new Blob([svg], { type: 'image/svg+xml' }))
    img.onload = () => {
      const canvas = document.createElement('canvas')
      canvas.width = img.width * scale
      canvas.height = img.height * scale
      const ctx = canvas.getContext('2d')
      if (!ctx) { URL.revokeObjectURL(url); reject(new Error('no canvas')); return }
      ctx.fillStyle = '#ffffff'
      ctx.fillRect(0, 0, canvas.width, canvas.height)
      ctx.scale(scale, scale)
      ctx.drawImage(img, 0, 0)
      URL.revokeObjectURL(url)
      canvas.toBlob((blob) => { if (blob) { download(blob, `${name}.png`); resolve() } else reject(new Error('PNG encoding failed')) }, 'image/png')
    }
    img.onerror = () => { URL.revokeObjectURL(url); reject(new Error('could not render the SVG')) }
    img.src = url
  })
}
