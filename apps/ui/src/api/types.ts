// Types mirroring the control-plane JSON API (apps/control_plane/doc/openapi.yaml).

export interface Project {
  id: string // public_id (uuid)
  name: string
}

export interface PlanManifestSummary {
  id: number
  revision: number
  state: 'draft' | 'accepted'
  schema_version: string
  content_sha256: string
}

export interface Plan {
  id: string // public_id
  title: string
  created_at: string
  manifests?: PlanManifestSummary[]
}

export interface Manifest {
  id: number
  plan_id: string
  revision: number
  schema_version: string
  canonicalization: string
  content_sha256: string
  state: 'draft' | 'accepted'
  accepted_at: string | null
  content?: Record<string, unknown>
}

export type AttemptState = 'pending' | 'running' | 'succeeded' | 'failed' | 'cancelled'

export interface Attempt {
  public_id: string
  sequence: number
  state: AttemptState
  started_at: string | null
  finished_at: string | null
}

export type RunState = 'pending' | 'active' | 'finished' | 'failed' | 'cancelled'

export interface Run {
  public_id: string
  manifest_id: number
  repetition_index: number
  state: RunState
  created_at: string
  updated_at: string
  attempts?: Attempt[]
}

export interface GrantSecret {
  role: string
  machine_identity: string
  secret: string
  attempt_ref: string
  resource_refs: string[]
  operations: string[]
  expires_at: string
}

export type MeasurementOutcome = 'valid' | 'partial' | 'failed'
export type MeasurementClass = 'hardware_measured' | 'software_estimated' | 'simulated' | 'imported'

export interface Result {
  public_id: string
  run_id: string
  attempt_id: string
  artifact_id: string | null
  measurement_outcome: MeasurementOutcome
  measurement_class: MeasurementClass
  observable: string | null
  boundary: string | null
  gross_energy_j: number | null
  coverage: { known: boolean; fraction: number | null } | null
  analysis_method: string
  analysis_version: string
  content_sha256: string
  created_at: string
  document?: Record<string, unknown>
}

export interface Artifact {
  public_id: string
  kind: string
  state: 'pending' | 'sealed' | 'rejected'
  created_at: string
}

export interface Pagination {
  page: number
  per_page: number
  total: number
}
