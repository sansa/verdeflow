import { render, screen } from '@testing-library/react'
import { MemoryRouter } from 'react-router-dom'
import { describe, expect, it } from 'vitest'
import { Breadcrumb } from './Breadcrumb'

describe('Breadcrumb', () => {
  it('renders ancestor levels as links and the last level as the current page', () => {
    render(
      <MemoryRouter>
        <Breadcrumb
          trail={[
            { label: 'Projects', to: '/projects' },
            { label: 'Demo lab', to: '/projects/1' },
            { label: 'Run abc' },
          ]}
        />
      </MemoryRouter>,
    )

    const projects = screen.getByText('Projects')
    expect(projects.tagName).toBe('A')
    expect(projects.getAttribute('href')).toBe('/projects')

    expect(screen.getByText('Demo lab').tagName).toBe('A')

    const current = screen.getByText('Run abc')
    expect(current.tagName).toBe('SPAN')
    expect(current.getAttribute('aria-current')).toBe('page')

    expect(screen.getByLabelText('Go back')).toBeTruthy()
  })
})
