import { render, screen, waitFor } from '@testing-library/react'
import { MemoryRouter } from 'react-router-dom'
import { afterEach, describe, expect, it, vi } from 'vitest'
import { api } from '../api/client'
import type { SeriesQueueEntry } from '../api/types'
import { SeriesQueueCard } from './SeriesQueueCard'

const entry = (id: string, state: SeriesQueueEntry['state'], revision: number, queuePosition: number | null): SeriesQueueEntry => ({
  id, name: `Series ${id}`, label: id === 'b' ? 'night' : null, state, queue_position: queuePosition, total: 101, position: state === 'running' ? 12 : 0, created_at: '', started_at: null,
  manifest: { id: revision, revision, plan_id: 'p', plan_title: 'Main runs' },
})

describe('SeriesQueueCard', () => {
  afterEach(() => vi.restoreAllMocks())

  it('shows the running series, then the queued ones in order', async () => {
    vi.spyOn(api, 'seriesQueue').mockResolvedValue({
      active: [entry('a', 'running', 1, null)],
      queued: [entry('b', 'queued', 2, 1), entry('c', 'queued', 3, 2)],
    })
    render(<MemoryRouter><SeriesQueueCard projectId="p-1" /></MemoryRouter>)
    await waitFor(() => expect(screen.getByText('Series queue')).toBeTruthy())
    const items = screen.getAllByRole('listitem').map((li) => li.textContent)
    expect(items[0]).toContain('Main runs · Manifest #1')
    expect(items[0]).toContain('12 of 101 runs started')
    expect(items[1]).toContain('#1 in queue')
    expect(items[1]).toContain('Series b')
    expect(items[1]).toContain('night')
    expect(items[2]).toContain('Manifest #3')
  })

  it('is hidden when nothing is running or queued', async () => {
    const spy = vi.spyOn(api, 'seriesQueue').mockResolvedValue({ active: [], queued: [] })
    const { container } = render(<MemoryRouter><SeriesQueueCard projectId="p-1" /></MemoryRouter>)
    await waitFor(() => expect(spy).toHaveBeenCalled())
    expect(container.innerHTML).toBe('')
  })
})
