// Project roles as defined in doc/SECURITY_ARCHITECTURE.md, and readable
// messages for the membership API's refusals.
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
    case 'missing_parameter':
      return 'Fill in all fields.'
    default:
      return `${fallback} (${err.message})`
  }
}
