import { fireEvent, render, screen, waitFor, within } from '@testing-library/react'
import { MemoryRouter } from 'react-router-dom'
import { describe, expect, it, vi } from 'vitest'
import type { RunsPage, RunsQuery, RunSummary } from '../api/types'
import { RunsTable } from './RunsTable'

const run = (i: number): RunSummary => ({
  public_id: `run-${String(i).padStart(4, '0')}`, manifest_id: 1, repetition_index: i, state: 'finished',
  created_at: '2026-12-01T10:00:00Z', updated_at: '2026-12-01T10:00:00Z', attempt_count: 1, latest_attempt_state: 'succeeded',
  latest_result: { public_id: `res-${i}`, measurement_outcome: 'valid', measurement_class: 'simulated', gross_energy_j: i, coverage: null, created_at: '' },
})

/** A fake server with 60 runs that records the queries it was asked. */
function server() {
  const queries: RunsQuery[] = []
  const fetchPage = vi.fn(async (q: RunsQuery): Promise<RunsPage> => {
    queries.push(q)
    const all = Array.from({ length: 60 }, (_, i) => run(i + 1)).filter(() => !q.outcome || q.outcome === 'valid')
    const sorted = q.dir === 'asc' ? all : [...all].reverse()
    const per = q.per_page ?? 25
    const page = q.page ?? 1
    return { runs: sorted.slice((page - 1) * per, page * per), pagination: { page, per_page: per, total: all.length, total_pages: Math.max(1, Math.ceil(all.length / per)) },
      unfiltered_total: 60, sort: q.sort ?? 'started', dir: q.dir ?? 'desc' }
  })
  return { fetchPage, queries }
}

const rows = () => within(screen.getByRole('table')).getAllByRole('row').slice(1)

describe('RunsTable (server-paged)', () => {
  it('loads one page, newest first, and pages on the server', async () => {
    const { fetchPage, queries } = server()
    render(<MemoryRouter><RunsTable projectId="p" fetchPage={fetchPage} /></MemoryRouter>)
    await waitFor(() => expect(rows()).toHaveLength(25))
    expect(queries[0]).toMatchObject({ page: 1, per_page: 25, sort: 'started', dir: 'desc' })
    expect(screen.getByText(/Showing 1–25 of 60 runs/)).toBeTruthy()

    fireEvent.click(screen.getByRole('button', { name: 'Page 3' }))
    await waitFor(() => expect(screen.getByText(/Showing 51–60 of 60 runs/)).toBeTruthy())
    expect(queries.at(-1)).toMatchObject({ page: 3 })
    expect(rows()).toHaveLength(10)
  })

  it('sorts by a column header, toggling direction, and goes back to page 1', async () => {
    const { fetchPage, queries } = server()
    render(<MemoryRouter><RunsTable projectId="p" fetchPage={fetchPage} /></MemoryRouter>)
    await waitFor(() => expect(rows()).toHaveLength(25))
    fireEvent.click(screen.getByRole('button', { name: 'Page 2' }))
    await waitFor(() => expect(queries.at(-1)).toMatchObject({ page: 2 }))

    const header = screen.getByRole('button', { name: /Gross energy/ })
    fireEvent.click(header)
    await waitFor(() => expect(queries.at(-1)).toMatchObject({ sort: 'energy', dir: 'desc', page: 1 }))
    expect(header.closest('th')!.getAttribute('aria-sort')).toBe('descending')
    fireEvent.click(header)
    await waitFor(() => expect(queries.at(-1)).toMatchObject({ sort: 'energy', dir: 'asc' }))
  })

  it('sends filters to the server and shows the unfiltered total', async () => {
    const { fetchPage, queries } = server()
    render(<MemoryRouter><RunsTable projectId="p" fetchPage={fetchPage} /></MemoryRouter>)
    await waitFor(() => expect(rows()).toHaveLength(25))
    fireEvent.click(screen.getByRole('combobox', { name: 'Outcome' }))
    fireEvent.click(screen.getAllByRole('option').find((o) => o.textContent?.includes('Partial'))!)
    await waitFor(() => expect(queries.at(-1)).toMatchObject({ outcome: 'partial', page: 1 }))
    await waitFor(() => expect(screen.getByText(/No runs match these filters/)).toBeTruthy())
  })

  it('changes the page size', async () => {
    const { fetchPage, queries } = server()
    render(<MemoryRouter><RunsTable projectId="p" fetchPage={fetchPage} /></MemoryRouter>)
    await waitFor(() => expect(rows()).toHaveLength(25))
    fireEvent.click(screen.getByRole('combobox', { name: 'Per page' }))
    fireEvent.click(screen.getByRole('option', { name: '50' }))
    await waitFor(() => expect(queries.at(-1)).toMatchObject({ per_page: 50, page: 1 }))
    await waitFor(() => expect(rows()).toHaveLength(50))
  })
})
