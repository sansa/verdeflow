import { act, fireEvent, render, screen } from '@testing-library/react'
import { useState } from 'react'
import { describe, expect, it } from 'vitest'
import { addDays, dayKey, inRange, monthGrid, rangeLabel, type DateRange } from '../dateRange'
import { filtersToQuery, isFiltered, NO_FILTERS } from '../runFilters'
import { ConfirmProvider } from './ConfirmDialog'
import { useConfirm } from './confirm'
import { DateRangePicker } from './DateRangePicker'
import { Select } from './Select'

function Controlled() {
  const [value, setValue] = useState('')
  return (
    <>
      <Select ariaLabel="Fruit" value={value} onChange={setValue} placeholder="Pick one" options={[
        { value: 'apple', label: 'Apple' },
        { value: 'banana', label: 'Banana', disabled: true },
        { value: 'cherry', label: 'Cherry' },
      ]} />
      <output data-testid="value">{value}</output>
    </>
  )
}

describe('Select', () => {
  it('opens on click and picks an option', () => {
    render(<Controlled />)
    const trigger = screen.getByRole('combobox', { name: 'Fruit' })
    expect(trigger.textContent).toContain('Pick one')
    fireEvent.click(trigger)
    expect(trigger.getAttribute('aria-expanded')).toBe('true')
    fireEvent.click(screen.getByRole('option', { name: 'Cherry' }))
    expect(screen.getByTestId('value').textContent).toBe('cherry')
    expect(screen.queryByRole('listbox')).toBeNull()
  })

  it('is keyboard operable and skips disabled options', () => {
    render(<Controlled />)
    const trigger = screen.getByRole('combobox', { name: 'Fruit' })
    fireEvent.keyDown(trigger, { key: 'ArrowDown' }) // opens on Apple
    fireEvent.keyDown(trigger, { key: 'ArrowDown' }) // Banana is disabled: lands on Cherry
    fireEvent.keyDown(trigger, { key: 'Enter' })
    expect(screen.getByTestId('value').textContent).toBe('cherry')
    fireEvent.keyDown(trigger, { key: 'ArrowDown' })
    fireEvent.keyDown(trigger, { key: 'Escape' })
    expect(screen.queryByRole('listbox')).toBeNull()
  })
})

function Asker() {
  const confirm = useConfirm()
  const [answer, setAnswer] = useState('')
  return (
    <>
      <button onClick={async () => setAnswer(String(await confirm({ title: 'Discard draft?', message: 'Gone for good.', tone: 'danger', confirmLabel: 'Discard' }))) }>
        ask
      </button>
      <output data-testid="answer">{answer}</output>
    </>
  )
}

describe('ConfirmDialog', () => {
  it('resolves true on confirm and false on Escape, focusing Cancel first', async () => {
    render(<ConfirmProvider><Asker /></ConfirmProvider>)
    fireEvent.click(screen.getByText('ask'))
    const dialog = screen.getByRole('alertdialog', { name: 'Discard draft?' })
    expect(dialog.textContent).toContain('Gone for good.')
    expect(document.activeElement?.textContent).toBe('Cancel')
    await act(async () => { fireEvent.click(screen.getByRole('button', { name: 'Discard' })) })
    expect(screen.getByTestId('answer').textContent).toBe('true')
    expect(screen.queryByRole('alertdialog')).toBeNull()

    fireEvent.click(screen.getByText('ask'))
    await act(async () => { fireEvent.keyDown(document, { key: 'Escape' }) })
    expect(screen.getByTestId('answer').textContent).toBe('false')
  })
})

describe('dateRange', () => {
  it('filters by local calendar day, inclusive', () => {
    const today = dayKey(new Date())
    const range = { from: addDays(today, -1), to: today }
    expect(inRange(new Date().toISOString(), range)).toBe(true)
    expect(inRange(new Date(Date.now() - 3 * 86400_000).toISOString(), range)).toBe(false)
    expect(inRange(new Date().toISOString(), { from: null, to: null })).toBe(true)
  })

  it('labels ranges and builds Monday-first month grids', () => {
    expect(rangeLabel({ from: null, to: null })).toBe('All dates')
    expect(rangeLabel({ from: '2026-12-01', to: '2026-12-01' }, '2026-12-01')).toBe('Today')
    const grid = monthGrid(2026, 11) // December 2026 starts on a Tuesday
    expect(grid).toHaveLength(42)
    expect(grid[0]).toBe('2026-11-30')
    expect(grid[1]).toBe('2026-12-01')
  })
})

function Picker() {
  const [range, setRange] = useState<DateRange>({ from: null, to: null })
  return (
    <>
      <DateRangePicker value={range} onChange={setRange} ariaLabel="Started" />
      <output data-testid="range">{`${range.from}..${range.to}`}</output>
    </>
  )
}

describe('DateRangePicker', () => {
  it('picks a start then an end day', () => {
    render(<Picker />)
    fireEvent.click(screen.getByRole('button', { name: /Started: All dates/ }))
    const days = screen.getAllByRole('gridcell')
    const first = days.find((d) => d.getAttribute('data-day')?.endsWith('-01') && !d.className.includes('outside'))!
    const third = days.find((d) => d.getAttribute('data-day')?.endsWith('-03') && !d.className.includes('outside'))!
    fireEvent.click(first)
    expect(screen.getByText('Now pick an end day')).toBeTruthy()
    fireEvent.click(third)
    expect(screen.getByTestId('range').textContent).toBe(`${first.dataset.day}..${third.dataset.day}`)
    expect(screen.queryByRole('dialog')).toBeNull()
  })

  it('applies a preset', () => {
    render(<Picker />)
    fireEvent.click(screen.getByRole('button', { name: /Started/ }))
    fireEvent.click(screen.getByRole('button', { name: 'Today' }))
    const today = dayKey(new Date())
    expect(screen.getByTestId('range').textContent).toBe(`${today}..${today}`)
  })
})

describe('run filters', () => {
  it('build the server query, with local calendar days as an exclusive ISO range', () => {
    expect(filtersToQuery(NO_FILTERS)).toEqual({
      state: undefined, outcome: undefined, measurement_class: undefined, attempt: undefined, condition: undefined,
      started_from: undefined, started_to: undefined,
    })
    const q = filtersToQuery({ ...NO_FILTERS, state: 'finished', outcome: 'none', condition: 'load', dates: { from: '2026-12-01', to: '2026-12-03' } })
    expect([q.state, q.outcome, q.condition]).toEqual(['finished', 'none', 'load'])
    expect(q.started_from).toBe(new Date(2026, 11, 1).toISOString())
    expect(q.started_to).toBe(new Date(2026, 11, 4).toISOString()) // the day after the last, exclusive
    expect(isFiltered(NO_FILTERS)).toBe(false)
    expect(isFiltered({ ...NO_FILTERS, attempt: 'failed' })).toBe(true)
  })
})
