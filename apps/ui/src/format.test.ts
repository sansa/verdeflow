import { describe, expect, it } from 'vitest'
import { coverageLabel, energyLabel } from './format'

describe('energyLabel', () => {
  it('formats joules to at most two decimals', () => {
    expect(energyLabel(12.323943)).toBe(`${(12.32).toLocaleString()} J`)
  })

  it('shows a dash when there is no energy', () => {
    expect(energyLabel(null)).toBe('—')
    expect(energyLabel(undefined)).toBe('—')
  })
})

describe('coverageLabel', () => {
  it('shows a known fraction as a percentage', () => {
    expect(coverageLabel({ known: true, fraction: 0.9351 })).toBe('94%')
  })

  it('never shows unknown coverage as a number', () => {
    expect(coverageLabel({ known: false, fraction: null })).toBe('unknown')
    expect(coverageLabel(null)).toBe('—')
  })
})
