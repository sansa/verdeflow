// Project roles as defined in doc/SECURITY_ARCHITECTURE.md, and readable
// messages for the membership and invitation APIs' refusals.
import { ApiError } from './api/client'
import type { ProjectRole } from './api/types'

export const ROLE_INFO: Record<ProjectRole, { label: string; description: string }> = {
  viewer: { label: 'Viewer', description: 'Reads results and evidence.' },
  researcher: { label: 'Researcher', description: 'Plans, submits, and runs experiments.' },
  project_maintainer: { label: 'Maintainer', description: 'Researcher rights plus managing members.' },
  lab_operator: { label: 'Lab operator', description: 'Lab maintenance; only for accounts approved as lab operators.' },
}

export function roleLabel(role: ProjectRole | null | undefined): string {
  return role ? ROLE_INFO[role]?.label ?? role : 'Not a member'
}

export function membershipError(err: unknown, fallback: string): string {
  if (!(err instanceof ApiError)) return fallback
  const body = err.body as { error?: string; details?: string[] } | null
  switch (body?.error) {
    case 'user_not_found':
      return 'No account with that email. Accounts are created by an administrator for now.'
    case 'already_member':
      return 'That account is already a member of this project.'
    case 'last_maintainer':
      return 'A project needs at least one maintainer. Make someone else a maintainer first.'
    case 'invalid_record':
      return body.details?.length ? body.details.join('; ') : fallback
    case 'account_exists':
      return 'That email already has an account. Add it as a member instead.'
    case 'invitation_invalid':
      return 'This invitation is no longer valid. It may have expired, been revoked, or already been used. Ask for a new one.'
    case 'rate_limited':
      return 'Too many attempts. Wait a few minutes and try again.'
    case 'cannot_change_self':
      return "You can't remove your own administrator rights or disable your own account."
    case 'last_system_admin':
      return 'The installation needs at least one active system administrator.'
    case 'lab_operator_memberships': {
      const projects = (body as { projects?: string[] }).projects ?? []
      return `Still a lab operator in ${projects.join(', ') || 'a project'}; change that role first.`
    }
    case 'account_disabled':
      return 'This account is disabled. Contact an administrator.'
    case 'invalid_reset_token':
      return 'This reset link is no longer valid. It may have expired or already been used. Request a new one.'
    case 'invalid_current_password':
      return 'Your current password is not correct.'
    case 'invalid_expiry':
      return 'Choose a valid expiry date.'
    case 'missing_parameter':
      return 'Fill in all fields.'
    default:
      return `${fallback} (${err.message})`
  }
}

// Roles an invitation may grant: a new account is never an approved lab operator.
export const INVITABLE_ROLES: ProjectRole[] = ['viewer', 'researcher', 'project_maintainer']
