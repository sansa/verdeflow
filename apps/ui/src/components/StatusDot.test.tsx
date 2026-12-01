import { render, screen } from '@testing-library/react'
import { describe, expect, it } from 'vitest'
import { StatusDot } from './StatusDot'
import { deviceStatus, projectStatus } from './status'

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

describe('projectStatus', () => {
  const base = { plans: 1, runs: 2, members: 1, last_run_at: null }
  it('prefers in-progress runs over the last outcome', () => {
    expect(projectStatus({ ...base, active_runs: 1, last_run_state: 'failed' }).variant).toBe('info')
  })
  it('maps the last run state', () => {
    expect(projectStatus({ ...base, active_runs: 0, last_run_state: 'finished' }).variant).toBe('success')
    expect(projectStatus({ ...base, active_runs: 0, last_run_state: 'failed' }).variant).toBe('danger')
    expect(projectStatus({ ...base, active_runs: 0, runs: 0, last_run_state: null })).toEqual({ variant: 'neutral', label: 'No runs yet' })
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
