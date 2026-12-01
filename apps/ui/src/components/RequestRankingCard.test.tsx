import { fireEvent, render, screen, within } from '@testing-library/react'
import { describe, expect, it } from 'vitest'
import type { RequestEnergy } from '../stats'
import { RequestRankingCard } from './RequestRankingCard'

const row = (index: number, name: string, energy: number, p95: number, rps: number, errors = 0): RequestEnergy => ({
  index, name, method: 'GET', path: `/api/${name}`,
  energy: { n: 3, mean: energy, sd: 0.1, ci95: 0.2 }, values: [energy],
  rps, p50: p95 / 3, p95, p99: p95 * 2, errors, requests: 1000, late: 0,
})

const rows = [row(0, 'owners', 2.0, 9, 500), row(1, 'vets', 5.0, 4, 480), row(2, 'pets', 3.0, 20, 300, 5)]
const order = () => within(screen.getByRole('table')).getAllByRole('row').slice(1).map((tr) => tr.querySelector('td:nth-child(2) div')!.textContent!.replace(/(Worst|Best)$/, ''))
const bars = () => [...document.querySelectorAll<HTMLElement>('.heat-bar span')].map((s) => s.style.background)

describe('RequestRankingCard', () => {
  it('ranks by energy per request by default, worst first, with a heat scale', () => {
    render(<RequestRankingCard rows={rows} />)
    expect(order()).toEqual(['vets', 'pets', 'owners'])
    const [worst, , best] = bars()
    expect(worst).toBe('rgb(194, 41, 41)') // hsl(0, 65%, 46%): red
    expect(best).toBe('rgb(41, 194, 66)') // hsl(130, 65%, 46%): green
    expect(screen.getByText('Worst')).toBeTruthy()
    expect(screen.getByText('×2.5')).toBeTruthy() // vets vs owners
  })

  it('re-ranks by the chosen view: p95, throughput (lower is worse), errors', () => {
    render(<RequestRankingCard rows={rows} />)
    fireEvent.click(screen.getByRole('button', { name: 'Latency p95' }))
    expect(screen.getByRole('button', { name: 'Latency p95' }).getAttribute('aria-pressed')).toBe('true')
    expect(order()).toEqual(['pets', 'owners', 'vets'])

    fireEvent.click(screen.getByRole('button', { name: 'Throughput' }))
    expect(order()).toEqual(['pets', 'vets', 'owners']) // the slowest throughput is worst

    fireEvent.click(screen.getByRole('button', { name: 'Error rate' }))
    expect(order()[0]).toBe('pets')
    expect(screen.getByText('0.50%')).toBeTruthy()
  })
})
