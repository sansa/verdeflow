import { describe, expect, it } from 'vitest'
import type { SeriesOption } from './api/types'
import { describeFilters, filtersToQuery, isFiltered, NO_FILTERS, seriesLabels } from './runFilters'

const OPTIONS: SeriesOption[] = [
  { id: 's1', name: 'Desktop idle', label: 'desktop', revision: 1 },
  { id: 's2', name: 'Headless idle', label: 'headless', revision: 1 },
  { id: 's3', name: 'Series 3', label: 'desktop', revision: 1 },
  { id: 's4', name: 'Series 4', label: null, revision: 2 },
]

describe('run filters with series', () => {
  it('sends series and label to the server and counts them as filters', () => {
    expect(isFiltered(NO_FILTERS)).toBe(false)
    const f = { ...NO_FILTERS, series: 's2', seriesLabel: 'headless' }
    expect(isFiltered(f)).toBe(true)
    expect(filtersToQuery(f)).toMatchObject({ series: 's2', series_label: 'headless' })
    expect(filtersToQuery(NO_FILTERS).series).toBeUndefined()
  })

  it('describes the active filters in words, naming the series', () => {
    expect(describeFilters(NO_FILTERS, OPTIONS)).toBe('')
    expect(describeFilters({ ...NO_FILTERS, series: 's1', outcome: 'valid' }, OPTIONS)).toBe('series “Desktop idle” · outcome valid')
    expect(describeFilters({ ...NO_FILTERS, seriesLabel: 'headless' }, OPTIONS)).toBe('label “headless”')
  })

  it('lists each label once, sorted', () => {
    expect(seriesLabels(OPTIONS)).toEqual(['desktop', 'headless'])
    expect(seriesLabels()).toEqual([])
  })
})
