import { render, screen } from '@testing-library/react'
import { describe, expect, it } from 'vitest'
import { StatusPill } from './StatusPill'

describe('StatusPill', () => {
  it('maps a valid measurement to a success pill with a sentence-case label', () => {
    render(<StatusPill state="valid" />)
    expect(screen.getByText('Valid').className).toBe('pill success')
  })

  it('maps a failed state to a danger pill', () => {
    render(<StatusPill state="failed" />)
    expect(screen.getByText('Failed').className).toBe('pill danger')
  })

  it('maps a partial measurement to a warning pill', () => {
    render(<StatusPill state="partial" />)
    expect(screen.getByText('Partial').className).toBe('pill warning')
  })

  it('renders an unknown state as a neutral pill', () => {
    render(<StatusPill state="weird_state" />)
    expect(screen.getByText('Weird state').className).toBe('pill')
  })
})
