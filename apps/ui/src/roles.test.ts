import { describe, expect, it } from 'vitest'
import { ApiError } from './api/client'
import { INVITABLE_ROLES, membershipError, roleLabel } from './roles'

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

  it('explains invitation refusals and never offers lab operator by invitation', () => {
    expect(membershipError(new ApiError(422, { error: 'account_exists' }), 'x')).toMatch(/Add it as a member/)
    expect(membershipError(new ApiError(404, { error: 'invitation_invalid' }), 'x')).toMatch(/no longer valid/)
    expect(INVITABLE_ROLES).not.toContain('lab_operator')
  })

  it('explains account administration refusals', () => {
    expect(membershipError(new ApiError(422, { error: 'lab_operator_memberships', projects: ['Pi lab'] }), 'x')).toMatch(/Pi lab/)
    expect(membershipError(new ApiError(422, { error: 'last_system_admin' }), 'x')).toMatch(/at least one active/)
    expect(membershipError(new ApiError(422, { error: 'cannot_change_self' }), 'x')).toMatch(/your own/)
  })
})
