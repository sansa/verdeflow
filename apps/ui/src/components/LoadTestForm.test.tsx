import { fireEvent, render, screen } from '@testing-library/react'
import { useState } from 'react'
import { describe, expect, it } from 'vitest'
import { defaultDraft, draftToManifest, validateDraft, type LoadTestDraft } from '../loadTest'
import { LoadTestForm } from './LoadTestForm'

const channels = [{ channel: 'reg:channel/package-0', host: 'reg:host/lab', kind: 'rapl', model: 'Intel RAPL' }]

function Harness() {
  const [draft, setDraft] = useState<LoadTestDraft>(() => defaultDraft(channels[0]))
  const errors = validateDraft(draft)
  return (
    <>
      <LoadTestForm draft={draft} onChange={setDraft} channels={channels} errors={errors} />
      <output data-testid="manifest">{Object.keys(errors).length ? 'invalid' : JSON.stringify(draftToManifest(draft))}</output>
    </>
  )
}

describe('LoadTestForm', () => {
  it('edits the request mix: add a request, set its path, method, and body', () => {
    render(<Harness />)
    expect(screen.getByText('57%')).toBeTruthy() // get owner: weight 4 of 7

    fireEvent.click(screen.getByRole('button', { name: '+ Add request' }))
    fireEvent.change(screen.getByLabelText('Request 4 path'), { target: { value: 'api/pets' } })
    fireEvent.change(screen.getByLabelText('Request 4 name'), { target: { value: 'create pet' } })
    fireEvent.click(screen.getByRole('combobox', { name: 'Request 4 method' }))
    fireEvent.click(screen.getByRole('option', { name: 'POST' })) // opens the body editor
    fireEvent.change(screen.getByPlaceholderText('{"firstName": "Load"}'), { target: { value: '{"name": "Rex"}' } })

    const manifest = JSON.parse(screen.getByTestId('manifest').textContent!)
    const added = manifest.workload.config.requests[3]
    expect(added).toEqual({ name: 'create pet', method: 'POST', path: 'api/pets', weight: 1, body: { name: 'Rex' } })
  })

  it('flags an invalid JSON body inline and blocks the manifest', () => {
    render(<Harness />)
    fireEvent.click(screen.getAllByRole('button', { name: /Body/ })[2]) // add owner's body
    const body = screen.getByDisplayValue(/"firstName": "Load"/)
    fireEvent.change(body, { target: { value: '{"firstName": ' } })
    expect(screen.getByText(/Not valid JSON/)).toBeTruthy()
    expect(screen.getByTestId('manifest').textContent).toBe('invalid')
  })

  it('removes a request and keeps at least one', () => {
    render(<Harness />)
    fireEvent.click(screen.getByRole('button', { name: 'Remove request 3' }))
    fireEvent.click(screen.getByRole('button', { name: 'Remove request 2' }))
    expect((screen.getByRole('button', { name: 'Remove request 1' }) as HTMLButtonElement).disabled).toBe(true)
  })
})
