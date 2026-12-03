import { fireEvent, render, screen, within } from '@testing-library/react'
import { describe, expect, it } from 'vitest'
import { summarize, type RequestEnergy } from '../stats'
import { RequestRankingCard } from './RequestRankingCard'

// A request with per-run values: energy (mJ), p95 (ms), throughput (req/s).
const row = (index: number, name: string, energy: number[], p95: number[], rps: number[], errors = 0): RequestEnergy => ({
  index, name, method: 'GET', path: `/api/${name}`,
  energy: summarize(energy), values: energy,
  rps: rps.reduce((a, b) => a + b, 0) / rps.length, p50: p95[0] / 3, p95: p95.reduce((a, b) => a + b, 0) / p95.length, p99: p95[0] * 2,
  errors, requests: 1000, late: 0,
  perRun: { p50: p95.map((x) => x / 3), p95, p99: p95.map((x) => x * 2), rps, errorPct: [errors / 10, errors / 10], latePct: [0, 0] },
})

// vets is clearly the most expensive; owners clearly the cheapest; pets in between.
const clear = [
  row(0, 'owners', [2.0, 2.1, 1.9], [9, 9.2, 8.8], [500, 500, 500]),
  row(1, 'vets', [5.0, 5.1, 4.9], [4, 4.1, 3.9], [480, 482, 478]),
  row(2, 'pets', [3.0, 3.1, 2.9], [20, 21, 19], [300, 302, 298], 5),
]
const order = () => within(screen.getByRole('table')).getAllByRole('row').slice(1)
  .map((tr) => tr.querySelector('td:nth-child(2) div')!.firstChild!.textContent!)
const badge = (kind: 'danger' | 'success') => document.querySelector(`tbody .pill.${kind}`)?.textContent ?? null
const bars = () => [...document.querySelectorAll<HTMLElement>('.heat-bar span')].map((s) => s.style.background)

describe('RequestRankingCard', () => {
  it('ranks by energy per request, worst first, with a heat scale', () => {
    render(<RequestRankingCard rows={clear} />)
    expect(order()).toEqual(['vets', 'pets', 'owners'])
    const [worst, , best] = bars()
    expect(worst).toBe('rgb(194, 41, 41)') // hsl(0, 65%, 46%): red
    expect(best).toBe('rgb(41, 194, 66)') // hsl(130, 65%, 46%): green
    expect(screen.getByText('×2.5')).toBeTruthy() // vets vs owners
  })

  it('marks Worst and Best only when clearly separated from every other request', () => {
    render(<RequestRankingCard rows={clear} />)
    expect(badge('danger')).toBe('Worst')
    expect(badge('success')).toBe('Best')
  })

  it('does not call a request Worst when its interval overlaps another', () => {
    const noisy = [
      row(0, 'owners', [3.6, 3.7, 3.8], [3, 3, 3], [500, 500, 500]),
      row(1, 'vets', [3.9, 4.2, 6.9], [3, 3, 3], [500, 500, 500]), // highest mean, one outlier
      row(2, 'pets', [3.1, 3.2, 3.2], [3, 3, 3], [500, 500, 500]),
    ]
    render(<RequestRankingCard rows={noisy} />)
    expect(order()[0]).toBe('vets')
    expect(badge('danger')).toBeNull()
    expect(screen.getByText('highest mean · overlaps others')).toBeTruthy()
    expect(badge('success')).toBeNull() // pets is lowest, but vets' wide interval overlaps it too
  })

  it('re-ranks by the chosen view: p95, throughput (lower is worse), errors', () => {
    render(<RequestRankingCard rows={clear} />)
    fireEvent.click(screen.getByRole('button', { name: 'Latency p95' }))
    expect(screen.getByRole('button', { name: 'Latency p95' }).getAttribute('aria-pressed')).toBe('true')
    expect(order()).toEqual(['pets', 'owners', 'vets'])

    fireEvent.click(screen.getByRole('button', { name: 'Throughput' }))
    expect(order()).toEqual(['pets', 'vets', 'owners']) // the lowest throughput is worst
    expect(badge('danger')).toBe('Worst')

    fireEvent.click(screen.getByRole('button', { name: 'Error rate' }))
    expect(order()[0]).toBe('pets')
    expect(screen.getByText('0.50%')).toBeTruthy()
  })
})

describe('RequestRankingCard: median and outliers', () => {
  // A request whose mean is inflated by one outlier run ranks first by mean, not by median.
  const spiky = [
    row(0, 'category', [140, 19, 23, 21, 18], [3, 3, 3, 3, 3], [30, 30, 30, 30, 30]),
    row(1, 'product', [34, 30, 35, 28, 27], [3, 3, 3, 3, 3], [30, 30, 30, 30, 30]),
    row(2, 'home', [12, 14, 11, 9, 8], [3, 3, 3, 3, 3], [30, 30, 30, 30, 30]),
  ]

  it('flags the outlier run and shows the median under the mean', () => {
    render(<RequestRankingCard rows={spiky} />)
    expect(order()[0]).toBe('category')
    const pill = screen.getByText('1 outlier run')
    expect(pill.getAttribute('title')).toMatch(/140\.00 mJ/)
    expect(screen.getByText('median 21.00 mJ')).toBeTruthy()
  })

  it('ranks by the median on request, without significance badges', () => {
    render(<RequestRankingCard rows={spiky} />)
    fireEvent.click(screen.getByRole('button', { name: 'Median' }))
    expect(order()).toEqual(['product', 'category', 'home'])
    expect(badge('danger')).toBeNull()
    expect(badge('success')).toBeNull()
    expect(screen.getByText('mean 44.20 mJ')).toBeTruthy()
  })
})
