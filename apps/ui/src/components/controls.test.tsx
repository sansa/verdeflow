import { act, fireEvent, render, screen } from '@testing-library/react'
import { useState } from 'react'
import { describe, expect, it } from 'vitest'
import { addDays, dayKey, inRange, monthGrid, rangeLabel, type DateRange } from '../dateRange'
import { matches, NO_FILTERS, type TableRun } from '../runFilters'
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
  const run = (over: Partial<TableRun>): TableRun => ({
    public_id: 'r', manifest_id: 1, repetition_index: 1, state: 'finished', created_at: new Date().toISOString(),
    updated_at: new Date().toISOString(), attempt_count: 1, latest_attempt_state: 'succeeded',
    latest_result: { public_id: 'x', measurement_outcome: 'valid', measurement_class: 'software_estimated', gross_energy_j: 10, coverage: null, created_at: '' },
    ...over,
  })

  it('combines state, outcome, class, and attempt filters', () => {
    expect(matches(run({}), NO_FILTERS)).toBe(true)
    expect(matches(run({}), { ...NO_FILTERS, state: 'failed' })).toBe(false)
    expect(matches(run({}), { ...NO_FILTERS, outcome: 'valid', measurementClass: 'software_estimated', attempt: 'succeeded' })).toBe(true)
    expect(matches(run({}), { ...NO_FILTERS, measurementClass: 'hardware_measured' })).toBe(false)
    expect(matches(run({ latest_result: null }), { ...NO_FILTERS, outcome: 'none' })).toBe(true)
    expect(matches(run({}), { ...NO_FILTERS, outcome: 'none' })).toBe(false)
  })
})
