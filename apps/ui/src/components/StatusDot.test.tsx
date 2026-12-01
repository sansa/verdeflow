import { render, screen } from '@testing-library/react'
import { describe, expect, it } from 'vitest'
import { StatusDot } from './StatusDot'
import { deviceStatus, activityStatus } from './status'

describe('StatusDot', () => {
  it('colours by state and labels itself for screen readers and tooltips', () => {
    render(<StatusDot state="quarantined" />)
    const dot = screen.getByRole('img', { name: 'Quarantined' })
    expect(dot.className).toContain('danger')
    expect(dot.getAttribute('title')).toBe('Quarantined')
  })

  it('pulses for in-progress states', () => {
    render(<StatusDot variant="info" label="2 runs in progress" />)
    expect(screen.getByRole('img', { name: '2 runs in progress' }).className).toContain('pulse')
  })
})

describe('activityStatus', () => {
  const base = {}
  it('prefers in-progress runs over the last outcome', () => {
    expect(activityStatus({ ...base, active_runs: 1, last_run_state: 'failed' }).variant).toBe('info')
  })
  it('maps the last run state', () => {
    expect(activityStatus({ ...base, active_runs: 0, last_run_state: 'finished' }).variant).toBe('success')
    expect(activityStatus({ ...base, active_runs: 0, last_run_state: 'failed' }).variant).toBe('danger')
    expect(activityStatus({ active_runs: 0, last_run_state: null })).toEqual({ variant: 'neutral', label: 'No runs yet' })
  })
})

describe('deviceStatus', () => {
  it('surfaces the most urgent channel state', () => {
    expect(deviceStatus(['available', 'quarantined'])).toEqual({ variant: 'danger', label: '1 of 2 channels quarantined' })
    expect(deviceStatus(['available', 'retired']).variant).toBe('success')
    expect(deviceStatus(['retired']).label).toBe('Retired')
    expect(deviceStatus([]).variant).toBe('neutral')
  })
})

describe('StatusLegend', () => {
  it('lists every meaning with its dot', async () => {
    const { StatusLegend } = await import('./StatusLegend')
    const { RUN_ACTIVITY_LEGEND } = await import('./status')
    render(<StatusLegend items={RUN_ACTIVITY_LEGEND} />)
    expect(screen.getAllByRole('listitem')).toHaveLength(5)
    expect(screen.getByRole('img', { name: 'Last run failed' }).className).toContain('danger')
    expect(screen.getByRole('img', { name: 'Run in progress' }).className).toContain('pulse')
  })
})
