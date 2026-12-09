import { describe, expect, it } from 'vitest'
import { escapeXml, fileBase, rankingSvg, ticks, wrap, type Figure } from './rankingExport'

const figure = (over: Partial<Figure> = {}): Figure => ({
  title: 'Net energy / request · PetClinic <dry> run',
  subtitle: 'Raspberry Pi 5 PMIC · 20 req/s fixed rate',
  unit: 'mJ per request',
  caption: 'Each request ran on its own at the same load, against an idle baseline.',
  credit: true,
  rows: [
    { rank: 1, name: 'd0 eager (N+1)', method: 'GET', path: 'api/experiment/d0/owners?lastName=Anderson&x=1', value: 16.21,
      valueText: '16.21 mJ ± 6.35', ciLo: 9.86, ciHi: 22.56, badness: 1, extra: 'Latency p95 185.6 ms · Throughput 20 req/s', badge: null },
    { rank: 2, name: 'd3 DTO projection', method: 'GET', path: 'api/experiment/d3/owners', value: -0.4,
      valueText: '-0.40 mJ', ciLo: null, ciHi: null, badness: 0, badge: 'Best' },
    { rank: 3, name: 'no data', method: null, path: null, value: null, valueText: '—', badness: 0 },
  ],
  ...over,
})

function parse(svg: string): Document {
  const doc = new DOMParser().parseFromString(svg, 'image/svg+xml')
  expect(doc.getElementsByTagName('parsererror')).toHaveLength(0)
  return doc
}

describe('rankingSvg', () => {
  it('is well-formed SVG on a white background with every row, escaped', () => {
    const svg = rankingSvg(figure())
    const doc = parse(svg)
    expect(doc.documentElement.getAttribute('width')).toBe('960')
    expect(doc.querySelector('rect')?.getAttribute('fill')).toBe('#ffffff')
    const text = doc.documentElement.textContent ?? ''
    expect(text).toContain('PetClinic <dry> run')
    expect(text).toContain('d0 eager (N+1)')
    expect(text).toContain('16.21 mJ ± 6.35')
    expect(text).toContain('lastName=Anderson&x=1')
    expect(text).toContain('(best)')
    expect(svg).not.toContain('<dry>')
  })

  it('draws a bar per valued row and a CI whisker where there is one', () => {
    const doc = parse(rankingSvg(figure()))
    const bars = [...doc.querySelectorAll('rect')].filter((r) => r.getAttribute('height') === '18')
    expect(bars).toHaveLength(2) // the row without a value has none
    const whiskers = [...doc.querySelectorAll('line')].filter((l) => l.getAttribute('stroke') === '#111827')
    expect(whiskers).toHaveLength(3) // one CI: the span and two caps
  })

  it('credits VerdeFlow unless asked not to', () => {
    expect(rankingSvg(figure())).toContain('Measured with VerdeFlow')
    expect(rankingSvg(figure({ credit: false }))).not.toContain('VerdeFlow')
  })
})

describe('figure helpers', () => {
  it('chooses round ticks that cover negative and positive values', () => {
    expect(ticks(0, 22.56)).toEqual([0, 10, 20, 30])
    expect(ticks(0, 16.2)).toEqual([0, 5, 10, 15, 20])
    const t = ticks(-0.4, 16.2)
    expect(t[0]).toBeLessThanOrEqual(-0.4)
    expect(t[t.length - 1]).toBeGreaterThanOrEqual(16.2)
  })

  it('wraps captions at word boundaries', () => {
    expect(wrap('aa bb cc dd', 5)).toEqual(['aa bb', 'cc dd'])
  })

  it('escapes XML and makes safe file names', () => {
    expect(escapeXml(`<a href="x">&'`)).toBe('&lt;a href=&quot;x&quot;&gt;&amp;&apos;')
    expect(fileBase('PetClinic dry run (hotspot) · Manifest #2 Energy / request mean')).toBe('petclinic-dry-run-hotspot-manifest-2-energy-request-mean')
  })
})
