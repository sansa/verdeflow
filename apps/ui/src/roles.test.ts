import { describe, expect, it } from 'vitest'
import { ApiError } from './api/client'
import { membershipError, roleLabel } from './roles'

describe('roles', () => {
  it('labels roles and non-members', () => {
    expect(roleLabel('project_maintainer')).toBe('Maintainer')
    expect(roleLabel(null)).toBe('Not a member')
  })

  it('explains membership refusals', () => {
    expect(membershipError(new ApiError(404, { error: 'user_not_found' }), 'x')).toMatch(/No account/)
    expect(membershipError(new ApiError(422, { error: 'last_maintainer' }), 'x')).toMatch(/at least one maintainer/)
    expect(membershipError(new ApiError(422, { error: 'invalid_record', details: ['Role requires lab operator approval'] }), 'x'))
      .toBe('Role requires lab operator approval')
    expect(membershipError(new Error('boom'), 'Could not add member.')).toBe('Could not add member.')
  })
})
