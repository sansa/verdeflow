// Types mirroring the control-plane JSON API (apps/control_plane/doc/openapi.yaml).

export type ProjectRole = 'viewer' | 'researcher' | 'project_maintainer' | 'lab_operator'

export interface Project {
  id: string // public_id (uuid)
  name: string
  role?: ProjectRole | null // the caller's role; null for a non-member system admin
  can_manage_members?: boolean // on show / create
  activity?: ProjectActivity // on the projects list
}

export interface ProjectActivity {
  plans: number
  runs: number
  active_runs: number // pending or active
  members: number
  last_run_state: RunState | null
  last_run_at: string | null
}

export interface Invitation {
  id: string
  email_address: string
  role: ProjectRole
  state: 'pending' | 'expired' | 'accepted' | 'revoked'
  invited_by: string
  expires_at: string
  created_at: string
}

// Delivery status of an invitation email: "unconfirmed" when the server cannot
// know (delivery disabled or errors suppressed) — share the link yourself.
export type InvitationEmail = 'sent' | 'failed' | 'unconfirmed'

export interface InvitationPreview {
  email_address: string
  role: ProjectRole
  project_name: string
  invited_by: string
  expires_at: string
}

export interface AdminUser {
  id: number
  email_address: string
  lab_operator: boolean
  system_admin: boolean
  disabled: boolean
  disabled_at: string | null
  you: boolean
  created_at: string
  memberships: { project_id: string; project_name: string; role: ProjectRole }[]
}

export interface AccountSession {
  id: number
  created_at: string
  user_agent: string | null
  ip_address: string | null
  current: boolean
}

export type TokenScope = 'experiments:read' | 'experiments:write' | 'artifacts:read'

export interface PersonalToken {
  id: string
  name: string
  scopes: TokenScope[]
  expires_at: string
  revoked_at: string | null
  last_used_at: string | null
}

export type MailSource = 'database' | 'credentials' | 'none'

export interface MailSettings {
  smtp_address: string
  smtp_port: number
  enable_starttls: boolean
  smtp_username: string | null
  smtp_authentication: 'plain' | 'login' | 'cram_md5' | null
  smtp_domain: string | null
  from_address: string
  password_set: boolean
  password_readable: boolean // false: the stored password can no longer be decrypted; enter it again
  updated_by: string | null
  updated_at: string
}

export interface MailSettingsState {
  source: MailSource // what applies right now
  settings: MailSettings | null // saved in the UI; null when none
  credentials: { configured: boolean; smtp_address: string | null; from_address: string }
}

export interface CoordinationClock {
  offset_s: number          // control-plane clock minus the participant's clock
  uncertainty_s: number | null // round-trip bound; null = unknown (never assumed zero)
  source_utc: string
  received_at: string
}

export interface CoordinationParticipant {
  role: 'target' | 'collector' | 'load_generator'
  machine_identity: string
  acknowledged: boolean
  started: boolean
  completed: boolean
  failed: boolean
  clock: CoordinationClock | null
  heartbeats?: number // liveness reports during long phases (#36)
  last_report_at?: string | null
  error?: string | null // the reason it reported with `fail`
}

export interface CoordinationSummary {
  attempt_id: string
  attempt_state: AttemptState
  participants: CoordinationParticipant[]
  window: { start_utc: string | null; stop_utc: string | null; duration_s: number | null; uncertainty_s: number | null; complete: boolean
    defined_by?: 'target' | 'load_generator' } | null
  // What the load generator applied during the window (its `complete` detail).
  load?: LoadSummary | null
  events: { role: string; operation: string; source_utc: string | null; received_at: string; rtt_s: number | null; command_id: string | null }[]
}

export type LoadSummary =
  | { kind: 'idle'; duration_s: number }
  | {
      kind: 'http_load'; target: string; paths: string[]; concurrency: number
      mode?: 'closed_loop' | 'fixed_rate'; rate_rps?: number | null; late?: number
      requests: number; ok: number; http_errors: number; transport_errors: number
      duration_s: number; rps: number
      latency_ms: LatencyMs
      per_request?: RequestLoad[]
    }

export interface LatencyMs { p50: number | null; p95: number | null; p99: number | null; max: number | null }

export interface RequestLoad {
  name: string; method: string; path: string; weight: number
  requests: number; ok: number; http_errors: number; transport_errors: number; late?: number
  latency_ms: LatencyMs
}

export interface Membership {
  id: number
  user_id: number
  email_address: string
  role: ProjectRole
  lab_operator_approved: boolean
  you: boolean
  created_at: string
}

export interface PlanManifestSummary {
  id: number
  revision: number
  state: 'draft' | 'accepted'
  schema_version: string
  content_sha256: string
  created_at?: string
  instruments?: string[] // instrument kinds, e.g. ['rapl']
  measurement_window_s?: number | null
  workload?: string | null // workload kind, e.g. http_load (run as a series)
  activity?: ManifestActivity
}

export interface PlanActivity {
  manifests: number
  accepted_manifests: number
  runs: number
  active_runs: number // pending or active
  last_run_state: RunState | null
  last_run_at: string | null
}

// Outcome counts use each run's latest result; energy statistics use valid results only.
export interface ManifestActivity {
  runs: number
  active_runs: number
  finished_runs: number
  failed_runs: number
  last_run_state: RunState | null
  last_run_at: string | null
  outcomes: { valid: number; partial: number; failed: number }
  valid_n: number
  mean_energy_j: number | null
  sd_energy_j: number | null
  per_request?: boolean // a per-request profile: no single mean energy
}

export interface Plan {
  id: string // public_id
  title: string
  created_at: string
  created_by?: string | null // creator's email; null for plans from before ownership was recorded
  can_write?: boolean // the caller may change this plan (its creator, a maintainer, or a system admin)
  manifests?: PlanManifestSummary[]
  activity?: PlanActivity // on the list and on show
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

// prime: a series' warm-up run, excluded from statistics.
export type RunCondition = 'load' | 'baseline' | 'prime'

// Series, load, and net figures for a run (#26). Net figures need a valid
// loaded result and a valid idle-baseline result: net power = loaded - baseline.
export interface RunComparison {
  series_id?: string | null
  series_name?: string | null
  series_label?: string | null
  series_position?: number | null
  request_index?: number | null // a per-request profile run: which request of the mix
  request_name?: string | null
  baseline_run_id?: string | null
  mean_power_w?: number | null
  window_s?: number | null
  baseline_mean_power_w?: number | null
  net_power_w?: number | null
  net_energy_j?: number | null
  net_mj_per_request?: number | null
}

export interface Run extends RunComparison {
  public_id: string
  manifest_id: number
  repetition_index: number
  state: RunState
  condition?: RunCondition
  created_at: string
  updated_at: string
  attempts?: Attempt[]
}

// A runs-list row: the run, its latest attempt state, and its latest result
// summary (null before a result exists).
export interface RunResultSummary {
  public_id: string
  measurement_outcome: MeasurementOutcome
  measurement_class: MeasurementClass
  gross_energy_j: number | null
  coverage: { known: boolean; fraction: number | null } | null
  created_at: string
}

export interface RunSummary extends Run {
  revision?: number // its manifest's revision (lists)
  attempt_count: number
  latest_attempt_state: AttemptState | null
  latest_result: RunResultSummary | null
  load?: LoadSummary | null // what the load generator applied in the window
}

export interface Series {
  id: string
  name: string
  label: string | null
  state: 'queued' | 'pending' | 'running' | 'finished' | 'failed' | 'cancelled'
  queue_position?: number | null // 1-based place in the series queue while queued
  repetitions: number
  baseline: boolean
  total: number // runs planned
  position: number // runs started
  cancel_requested: boolean
  error: string | null
  plan: { position: number; condition: RunCondition; repetition: number; request_index?: number }[]
  started_at: string | null
  finished_at: string | null
  created_at: string
  runs: { public_id: string; position: number; condition: RunCondition; request_index?: number | null; state: RunState }[]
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
  mean_power_w?: number | null // from the result document
  window_duration_s?: number | null
  quality_flags?: string[]
  acquisition_flags?: string[] // the collector's verdict: throttled, not_quiet, clipped, …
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
  total_pages?: number
}

export type RunSort = 'started' | 'repetition' | 'state' | 'outcome' | 'energy' | 'power' | 'rps' | 'p95' | 'net_mj' | 'revision'

/** Server-side runs list parameters (RunsQuery). */
export interface RunsQuery {
  page?: number
  per_page?: number
  sort?: RunSort
  dir?: 'asc' | 'desc'
  state?: string
  condition?: string
  attempt?: string
  outcome?: string
  measurement_class?: string
  request_index?: number
  started_from?: string // ISO 8601, inclusive
  started_to?: string // ISO 8601, exclusive
  series?: string // a series' public id
  series_label?: string
}

/** A series to filter runs by (every series of the unfiltered runs). */
export interface SeriesOption { id: string; name: string; label: string | null; revision: number }

export interface RunsPage {
  runs: RunSummary[]
  pagination: Pagination
  unfiltered_total: number
  sort: RunSort
  dir: 'asc' | 'desc'
  series_options?: SeriesOption[]
  outcome_counts?: { valid: number; partial: number; failed: number; none: number } // of the filtered runs
}

export interface SessionUser {
  id: number
  email_address: string
  lab_admin: boolean
  system_admin?: boolean
}

export type CommissionState = 'planned' | 'commissioning' | 'available' | 'maintenance' | 'quarantined' | 'retired'

export interface DeviceChannel {
  resource_id: string
  state: CommissionState
  version: number
  measurement_class: string | null
  observable: string | null
  boundary: string | null
  last_seen_at: string | null
  last_seen_by: string | null
}

// How the acquisition host reaches the instrument (a commissioning fact), e.g.
// an INA260's I2C bus and address.
export interface InstrumentConnection {
  i2c_bus?: number
  address?: number
  clock_source?: 'host_utc' | 'ntp_disciplined'
}

export interface DeviceInstrument {
  resource_id: string
  /** Created automatically from a source the machine's agent detected. */
  auto?: boolean
  model: string
  serial: string | null
  driver: string | null
  connection: InstrumentConnection
  state: CommissionState
  channels: DeviceChannel[]
}

/** A measurement source the device agent detected on its host. */
export interface DetectedSource {
  kind: string // pi5_pmic | powerjoular | codecarbon | rapl | utilization_tdp
  available: boolean
  detail: string
}

/** The host's inventory as its device agent last reported it (nulls are unknown). */
export interface DeviceInventory {
  collected_at?: string
  agent_version?: string
  hostname?: string | null
  arch?: string
  os?: { pretty_name: string | null; id: string | null; version_id: string | null; kernel: string | null }
  board?: { model: string | null; revision: string | null }
  cpu?: {
    model: string | null; vendor: string | null; logical_cores: number | null; max_mhz: number | null; min_mhz: number | null; governor: string | null
    scaling_max_mhz?: number | null; scaling_min_mhz?: number | null; arm_freq_mhz?: number | null
  }
  storage?: { root_device: string; filesystem: string; kind: 'nvme' | 'sd_or_emmc' | 'usb_or_sata' | 'other'; model: string | null; size_bytes: number | null } | null
  memory?: { total_bytes: number | null; swap_total_bytes: number | null }
  firmware?: { version: string | null; throttled: string | null }
  runtimes?: { python: string | null; java: string | null; docker: string | null }
  sources?: DetectedSource[]
}

export interface DeviceToken {
  id: string
  name: string
  created_at: string
  last_used_at: string | null
  revoked_at: string | null
}

/** The host's always-on device agent (vf-agent --daemon). */
export interface DeviceAgent {
  online: boolean
  last_seen_at: string | null
  info: { version?: string; arch?: string; os?: string; hostname?: string; ip?: string; running?: { attempt: string; role: string }[] }
  heartbeat_interval_s: number
  inventory: DeviceInventory
  inventory_at: string | null
  refresh_pending: boolean
  tokens: DeviceToken[]
}

export interface DeviceHost {
  resource_id: string
  slug?: string
  created_at?: string
  role: string
  state: CommissionState
  agent?: DeviceAgent
  instruments: DeviceInstrument[]
}

export interface AgentEvent {
  operation: string
  outcome: string
  at: string
  attempt_sequence: number | null
}

/** A project's container-registry login (the token is never returned). */
export interface RegistryCredential {
  id: string
  name: string
  registry: string
  username: string
  token_readable: boolean
  last_used_at: string | null
  created_at: string
  images: string[]
}

/** A container image a project runs (the software under test or a dependency). */
export interface ContainerImage {
  id: string
  name: string
  repository: string
  description: string | null
  registry_credential_id: string | null
  registry_credential: string | null
  created_at: string
}

/** A manifest's target deployed on its machine (#65). */
export interface Deployment {
  id: string
  state: 'pending' | 'deploying' | 'ready' | 'failed' | 'expired'
  machine_identity: string
  series_id: string | null
  error: string | null
  report: { containers?: string; logs?: string; compose_file?: string }
  images: Record<string, string> | null
  created_at: string
  claimed_at: string | null
  finished_at: string | null
}

/** The project's series that are running and waiting in the series queue (oldest first). */
export interface SeriesQueueEntry {
  id: string
  name: string
  label: string | null
  state: 'queued' | 'pending' | 'running'
  queue_position: number | null
  total: number
  position: number
  created_at: string
  started_at: string | null
  manifest: { id: number; revision: number; plan_id: string; plan_title: string }
}
export interface SeriesQueue { active: SeriesQueueEntry[]; queued: SeriesQueueEntry[] }
